import 'package:flutter/services.dart';

import 'dart:async';

import 'accounts.dart';

import 'package:uuid/uuid.dart';

import 'dart:io';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:yangyang/features/chat_service.dart';
import 'package:yangyang/features/plan.dart';
import 'package:yangyang/features/diary_store.dart' show todoRows;

import 'package:yangyang/api/client.g.dart' hide Archive;
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('首页选择对话模型', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = Transport();
    Completer<void>? delay;
    int status = 200;
    var reply = '模拟回复成功';
    final calls = <http.Request>[];
    addTearDown(link.close);
    final c = ProviderContainer(
      overrides: [
        chatClientFactory.overrideWithValue(
          () => MockClient((request) async {
            calls.add(request);
            await delay?.future;
            if (status == 408) throw TimeoutException('sk-private-fixture');
            if (status != 200) {
              return http.Response('sk-private-fixture', status);
            }
            return http.Response.bytes(
              utf8.encode(
                jsonEncode({
                  'usage': {'prompt_tokens': 8, 'completion_tokens': 4},
                  'choices': [
                    {
                      'message': {'content': reply},
                    },
                  ],
                }),
              ),
              200,
            );
          }),
        ),
        identityProvider.overrideWithValue(
          IdentityRepository(ApiClient(link), vault),
        ),
      ],
    );
    addTearDown(c.dispose);
    final repo = c.read(identityProvider);
    Future<void> hit(String label) async {
      debugPrint("tap $label");
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
      await t.pump(const Duration(milliseconds: 400));
      final f = find.text(label);
      for (var i = 0; i < 60 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(f, findsWidgets, reason: label);
      await Scrollable.ensureVisible(t.element(f.last), alignment: 0.5);
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
      await t.tap(f.last);
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
    }

    Future<void> see(String text) async {
      for (
        var i = 0;
        i < 100 && find.textContaining(text).evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.textContaining(text), findsWidgets, reason: text);
    }

    const offline = String.fromEnvironment('OFFLINE');
    const restore = bool.fromEnvironment('RESTORE') || offline != '';
    late String family;
    if (!restore) {
      await testAccount(
        repo,
        const bool.fromEnvironment('ADOPT')
            ? (Platform.isIOS ? '13900147510' : '13900147512')
            : Platform.isIOS
            ? '13900149700'
            : '13900149701',
        '虚构小禾',
      );
      final api = ApiClient(link);
      final homes = await repo.authenticated((a, t) => a.myRosters(t));
      if (homes.items.isEmpty) {
        final peer = await testSession(
          api,
          const bool.fromEnvironment('ADOPT')
              ? (Platform.isIOS ? '13900147520' : '13900147522')
              : Platform.isIOS
              ? '13900149900'
              : '13900149901',
          '虚构家人',
        );
        final inv = await api.invitePartner(
          PartnerRequest(
            yangyangId: (await repo.diaryOwner())!,
            requestId: const Uuid().v4(),
            intent: 'new_family',
          ),
          peer.token,
        );
        await repo.authenticated(
          (a, t) => a.acceptPartner(
            InvitationAction(invitationId: inv.invitationId),
            t,
          ),
        );
      }
      family = (await repo.authenticated((a, t) => a.myRosters(t)))
          .items
          .single
          .name;
    }
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    if (const bool.fromEnvironment('VOICE')) {
      const channel = MethodChannel('yangyang/voice');
      final supported = await channel.invokeMethod<bool>('available');
      debugPrint('voice on-device capability $supported');
      expect(supported, isNotNull);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var refused = true;
      Completer<String>? lateText;
      var stops = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'cancel') {
          stops++;
          return null;
        }
        if (refused) return null;
        return lateText == null ? '买面包，然后取快递，孩子上学，已用药' : await lateText.future;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final owner = (await repo.diaryOwner())!;
      final clean = ChatConnection(repo, owner, c.read(chatClientFactory));
      await clean.erase();
      clean.close();
      await hit('记一笔 · 语音记小事');
      const start = '开始本机转写（替换文字）';
      await hit(start);
      await see('未获权限');
      refused = false;
      await hit(start);
      await see('请先校对');
      await t.enterText(find.byType(TextField).last, '买纸巾，然后取快递，孩子上学，已用药，买纸巾');
      await hit('本机拆分并核对');
      await see('仅本机');
      await hit('买纸巾');
      await hit('核对外发正文');
      await see('仍可手动');
      expect(calls, isEmpty);
      final setup = ChatConnection(repo, owner, c.read(chatClientFactory));
      await setup.configure(
        'fixture/demo',
        'sk-unit-fake-12345',
        adultConsent: true,
      );
      setup.close();
      reply = '["采购"]';
      await hit('买纸巾');
      await hit('核对外发正文');
      await see('本次外发预览');
      await hit('取消');
      expect(calls, isEmpty);
      await hit('买纸巾');
      await hit('核对外发正文');
      await hit('确认授权并发送');
      await see('分类仅供核对');
      final body = utf8.decode(calls.single.bodyBytes);
      expect(body, contains('买纸巾'));
      for (final secret in ['孩子', '用药', '取快递', '面包']) {
        expect(body, isNot(contains(secret)));
      }
      await hit('放弃此项');
      await hit('放弃此项');
      await hit('核对待办');
      await hit('确认建立这一项');
      await see('已建立一项');
      await hit('核对待办');
      await hit('取消');
      await hit('核对待办');
      await hit('确认建立这一项');
      await hit('本机拆分并核对');
      await hit('放弃此项');
      await hit('放弃此项');
      await hit('核对待办');
      await hit('确认建立这一项');
      await see('可能已有相同');
      expect(
        (await todoRows(owner))
            .map((r) => r.title)
            .where((e) => ['买纸巾', '取快递', '孩子上学', '已用药'].contains(e)),
        unorderedEquals(['买纸巾', '取快递']),
      );
      await hit('核对待办');
      await see('仅建立待办');
      IdentityRepository.receiptScope.value++;
      await t.pumpAndSettle();
      await see('已失效，请重新核对');
      expect(find.textContaining('买纸巾'), findsNothing);
      expect(find.textContaining('取快递'), findsNothing);
      expect(find.text('确认建立这一项'), findsNothing);
      await hit('取消');
      Navigator.of(t.element(find.text('账号或家庭已变化'))).pop();
      await t.pumpAndSettle();
      await hit('记一笔 · 语音记小事');
      for (final event in ['cancel', 'background', 'family', 'session']) {
        if (event == 'session') {
          Navigator.of(t.element(find.text('账号或家庭已变化'))).pop();
          await t.pumpAndSettle();
          await hit('记一笔 · 语音记小事');
        }
        lateText = Completer<String>();
        final before = stops;
        await hit(start);
        if (event == 'cancel') {
          await hit('取消收音');
        } else if (event == 'background') {
          t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
          t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        } else if (event == 'family') {
          IdentityRepository.receiptScope.value++;
        } else {
          IdentityRepository.sessionRevision.value++;
        }
        lateText.complete('迟到文本');
        await t.pumpAndSettle();
        expect(stops, greaterThan(before));
        expect(find.text('迟到文本'), findsNothing);
      }
      return;
    }
    const adopt = bool.fromEnvironment('ADOPT');
    if (adopt && restore) {
      await hit('小家 · 运动');
      await hit('我已成年，查看本人计划');
      await see('组合训练');
      await see('3. 站姿提踵 · 20 秒 · 间歇 0 秒');
      final restored = decodePlans(
        await repo.dailyPlans((await repo.diaryOwner())!),
      ).values.single;
      expect(restored.training?.minutes, 17);
      expect(restored.training?.note, '虚构私密感受');
      await see('总时长 4 分钟');
      await see('虚构私密感受');
      expect(calls, isEmpty);
      return;
    }
    if (adopt || const bool.fromEnvironment('TRAINING')) {
      final owner = (await repo.diaryOwner())!;
      final setup = ChatConnection(repo, owner, c.read(chatClientFactory));
      await setup.configure(
        'fixture/demo',
        'sk-unit-fake-12345',
        adultConsent: true,
      );
      setup.close();

      final day = planDay(DateTime.now());
      var before = await repo.dailyPlans(owner);
      if (decodePlans(before)[day] == null) {
        before = await repo.dailyPlans(
          owner,
          save: DailyPlan(day, '骑行', 500, 31),
          expected: before,
        );
      }
      if (!adopt) {
        before = await repo.dailyPlans(
          owner,
          original: day,
          training: Training(Outcome.partial, 17, '虚构私密感受'),
          expected: before,
        );
      }
      for (final label in [
        '小家 · 运动',
        '我已成年，查看本人计划',
        'AI 生成训练草稿',
        '日常活动',
        '5 分钟',
        '无器材',
        '有基础',
        '排除跳跃',
        '预览外发内容',
      ]) {
        await hit(label);
      }
      await see('排除项：排除跳跃');
      await hit('取消');
      expect(calls, isEmpty);
      for (final code in [408, 200, 200]) {
        status = code;
        reply = calls.length == 1
            ? '[300,[["开合跳",80,30],["左右移步",80,30],["原地踏步",80,0]]]'
            : '[300,[["原地踏步",80,30],["左右移步",80,30],["站姿伸展",80,0]]]';
        await hit('预览外发内容');
        await hit('确认授权并发送');
        await see(
          code == 408
              ? '请求超时'
              : calls.length == 2
              ? '已拒绝草稿'
              : '总时长 5 分钟（含间歇）',
        );
        expect(await repo.dailyPlans(owner), before);
      }
      expect(calls.length, 3);
      for (final req in calls) {
        expect(req.url, silicon.endpoint);
        expect(req.headers['Authorization'], 'Bearer sk-unit-fake-12345');
        expect(jsonDecode(utf8.decode(req.bodyBytes)), {
          'model': 'fixture/demo',
          'stream': false,
          'max_tokens': 1024,
          'messages': [
            {
              'role': 'user',
              'content': '请为成人生成训练草稿。\n目标：日常活动\n可用时间：5 分钟\n器材：无器材\n经验：有基础\n排除项：排除跳跃\n仅可选：原地踏步、左右移步、站姿伸展、徒手半蹲、站姿提踵。仅返回 JSON 数组 [总秒数,[[动作名,动作秒数,随后间歇秒数],...]]。\n2 至 12 步，每步 15 至 90 秒，间歇 5 至 60 秒，末步间歇为 0。用整数，总时长含间歇，恰好 300 秒。',
            },
          ],
        });
      }
      if (adopt) {
        await hit('站姿提踵');
        await hit('20 秒');
        await see('总时长 4 分钟');
        await see('3. 站姿提踵 · 20 秒 · 间歇 0 秒');
        await hit('采用到今天');
        await see('替换 骑行');
        await hit('取消');
        expect(await repo.dailyPlans(owner), before);
        await hit('放弃草稿');
        expect(await repo.dailyPlans(owner), before);
        await hit('预览外发内容');
        await hit('确认授权并发送');
        await see('总时长 5 分钟');
        await hit('站姿提踵');
        await hit('20 秒');
        await see('总时长 4 分钟');
        await hit('采用到今天');
        await hit('确认采用');
        await see('已保存当天计划');
        await see('3. 站姿提踵 · 20 秒 · 间歇 0 秒');
        final saved = await repo.dailyPlans(owner);
        final plan = decodePlans(saved).values.single;
        expect(plan.start, 500);
        expect(plan.routine!.seconds, 240);
        await repo.dailyPlans(
          owner,
          original: day,
          training: Training(Outcome.partial, 17, '虚构私密感受'),
          expected: saved,
        );
        expect(calls.length, 4);
        return;
      }
      await hit('采用到今天');
      await see('今天已有实练登记');
      expect(await repo.dailyPlans(owner), before);
      await hit('返回手动安排');
      await see('我的运动计划');
      return;
    }
    if (const bool.fromEnvironment('SHOPPING')) {
      final owner = (await repo.diaryOwner())!;
      final setup = ChatConnection(repo, owner, c.read(chatClientFactory));
      await setup.configure(
        'fixture/demo',
        'sk-unit-fake-12345',
        adultConsent: true,
      );
      setup.close();
      await hit('待办');
      await hit('按位置找物品');
      await see('登记物品');
      await hit('汇总补货建议');
      await hit('整理成人清单');
      final field = find.byType(TextField);
      await t.enterText(field, '血压药 本人 1 20');
      await hit('预览模型整理内容');
      await see('仅限本机清单');
      const a = '纸巾 本人 2 12.50', b = '纸巾 伴侣 3 18';
      await t.enterText(field, '$a\n血压药 本人 1 20\n$b');
      Future<void> previewShopping() async {
        await hit('预览模型整理内容');
        await hit('第1行 · 纸巾');
        await hit('第3行 · 纸巾');
        await hit('核对外发正文');
      }

      await previewShopping();
      await hit('取消');
      expect(calls, isEmpty);
      reply = '[[2,"其他"],[1,"日用"]]';
      for (final code in [200, 408]) {
        status = code;
        await previewShopping();
        await see('1. 纸巾\n2. 纸巾');
        await hit('确认授权并发送');
        await see(code == 200 ? '候选分类' : '请求超时');
        expect(calls.length, code == 200 ? 1 : 2);
        final req = calls.last;
        expect(req.url, silicon.endpoint);
        expect(req.headers['Authorization'], 'Bearer sk-unit-fake-12345');
        expect(jsonDecode(utf8.decode(req.bodyBytes)), {
          'model': 'fixture/demo',
          'stream': false,
          'max_tokens': 1024,
          'messages': [
            {
              'role': 'user',
              'content': '请将成人购物清单按食品、日用、其他归类。仅返回 JSON 数组，每行一次，格式为 [行号,"类别"]，不加其他内容。\n1. 纸巾\n2. 纸巾',
            },
          ],
        });
        if (code == 200) {
          await see('第1行 · 日用');
          await see('第3行 · 其他');
        }
      }
      await hit(b);
      await hit('预览待办');
      await hit('确认生成本人待办');
      await see('采购 · $b · 负责人 · 我');
      final jobs = await todoRows(owner);
      expect(jobs.where((r) => r.title == '采购 · $b').single.state, 'restock:3');
      expect(jobs.any((r) => r.title == '采购 · $a'), false);
      expect(calls.length, 2);
      await ChatConnection(repo, owner, c.read(chatClientFactory)).erase();
      await hit('整理成人清单');
      await t.enterText(field, a);
      await hit('使用本机清单');
      await hit(a);
      await hit('预览待办');
      await see('已有同名在途单');
      await hit('取消');
      expect(calls.length, 2);
      debugPrint('SHOPPING_OK');
      return;
    }
    await hit('我的助手');
    if (offline != '') {
      await see('本机模式');
      final id = (await repo.diaryOwner())!;
      if (offline == 'save') {
        await t.enterText(find.byType(TextField), '明天 11:00 去公园');
        await t.tap(find.byTooltip('发送'));
        await see('个人待办草稿');
        await t.enterText(find.byType(TextField), '改到下午三点半');
        await t.tap(find.byTooltip('发送'));
        await see('15:30');
        await hit('核对并保存');
        await hit('保存待办');
        await see('已加入个人待办');
      }
      final row = (await todoRows(id)).firstWhere((r) => r.title == '去公园');
      final time = DateTime.fromMillisecondsSinceEpoch(row.due);
      expect([time.hour, time.minute], [15, 30]);
      expect(calls, isEmpty);
      debugPrint('OFFLINE_${offline}_OK');
      return;
    }
    if (restore) {
      await see('选择模型');
      await t.tap(find.byTooltip('AI 使用中心'));
      await see('外部对话未开启');
      await see('调用 5 次 · Token 未知');
      await see('已停止 · 费用未知');
      await hit('清除密钥');
      await hit('保留密钥');
      await hit('清除密钥');
      await hit('确认删除');
      await see('已删除本机密钥');
      await hit('选择模型');
      expect(find.textContaining('已保存在本机'), findsNothing);
      await t.tap(find.byType(CloseButton).last);
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), '提醒我明天上午十点买花');
      await t.tap(find.byTooltip('发送'));
      await see('个人待办草稿');
      expect(calls, isEmpty);
      debugPrint('RESTORE_OK');
      return;
    }
    await hit('选择模型');
    await see('DeepSeek-V4.1-Flash · 硅基流动');
    await hit('自定义对话模型 · 硅基流动');
    await t.enterText(
      find.byType(TextField).at(find.byType(TextField).evaluate().length - 2),
      'fixture/demo',
    );
    await t.enterText(find.byType(TextField).last, 'sk-unit-fake-12345');
    final check = find.byType(Checkbox);
    await Scrollable.ensureVisible(t.element(check), alignment: 0.5);
    await t.pumpAndSettle();
    await t.tap(check);
    await hit('保存并使用');
    await see('demo');
    await t.pumpAndSettle();
    expect(find.text('demo'), findsOneWidget);
    expect(calls, isEmpty);
    await hit('demo');
    await hit('更换密钥');
    await t.enterText(find.byType(TextField).last, 'sk-discard-fixture');
    await hit('取消更换');
    await hit('更换密钥');
    await t.enterText(find.byType(TextField).last, 'bad');
    await Scrollable.ensureVisible(t.element(check), alignment: 0.5);
    await t.pumpAndSettle();
    await t.tap(check);
    await hit('保存并使用');
    await see('请粘贴完整');
    await hit('取消更换');
    await hit('改用本机模式');
    await hit('选择模型');
    await see('已保存在本机');
    await hit('更换密钥');
    await t.enterText(find.byType(TextField).last, 'sk-replaced-fixture');
    await Scrollable.ensureVisible(t.element(check), alignment: 0.5);
    await t.pumpAndSettle();
    await t.tap(check);
    await hit('保存并使用');
    await see('demo');
    expect(calls, isEmpty);
    await t.enterText(find.byType(TextField), '描写春雨');
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('发送'));
    await t.pumpAndSettle();
    for (var i = 0; i < 80 && calls.isEmpty; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(calls, hasLength(1));
    expect(
      calls.single.headers['Authorization'] == 'Bearer sk-replaced-fixture',
      isTrue,
    );
    expect(calls.single.url, silicon.endpoint);
    expect(
      jsonDecode(utf8.decode(calls.single.bodyBytes))['model'],
      'fixture/demo',
    );
    await see('引用回复');
    expect(
      find.byWidgetPredicate((w) => w is SelectableText && w.data == '模拟回复成功'),
      findsOneWidget,
    );
    if (const bool.fromEnvironment('PROBE')) {
      await hit('demo');
      await hit('更换密钥');
      await t.enterText(find.byType(TextField).last, 'sk-private-fixture');
      await Scrollable.ensureVisible(t.element(check), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(check);
      var count = 1;
      for (final outcome in {
        200: '连接成功',
        401: 'API Key 无效',
        402: '余额不足',
        408: '请求超时',
      }.entries) {
        status = outcome.key;
        await hit('测试连接');
        await see(outcome.value);
        expect(calls, hasLength(++count));
        final request = calls.last;
        expect(request.url, silicon.endpoint);
        expect(
          request.headers['Authorization'] == 'Bearer sk-private-fixture',
          isTrue,
        );
        expect(jsonDecode(utf8.decode(request.bodyBytes)), {
          'model': 'fixture/demo',
          'messages': [
            {'role': 'user', 'content': '请只回复“你好”。'},
          ],
          'stream': false,
          'max_tokens': 128,
        });
        expect(
          find.byWidgetPredicate(
            (w) => w is Text && (w.data ?? '').contains('sk-private-fixture'),
          ),
          findsNothing,
        );
      }
      await t.ensureVisible(find.byType(CloseButton).last);
      await t.pumpAndSettle();
      await t.tap(find.byType(CloseButton).last);
      await t.pumpAndSettle();
      status = 200;
      await t.enterText(find.byType(TextField), '描写山林');
      await t.tap(find.byTooltip('发送'));
      await t.pumpAndSettle();
      for (var i = 0; i < 100 && calls.length < 6; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      await t.pumpAndSettle();
      expect(calls, hasLength(6));
      expect(
        calls.last.headers['Authorization'] == 'Bearer sk-replaced-fixture',
        isTrue,
      );
      await t.tap(find.byTooltip('AI 使用中心'));
      await see('调用 6 次');
      await see('本人测试连接');
      await see('超时 · 费用待核对');
      debugPrint('PROBE_OK');
      return;
    }
    Future<void> attach() async {
      await t.enterText(find.byType(TextField), '如何整理书桌？');
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('附加内容'));
      await hit('本次偏好');
      await hit('本次偏好 · 分步骤回答');
      await see('发送前核对');
    }

    await attach();
    await hit('取消');
    expect(calls, hasLength(1));
    await attach();
    Future<void> replies(int n) async {
      final f = find.text('引用回复');
      for (var i = 0; i < 150 && f.evaluate().length < n; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(f, findsNWidgets(n));
      await t.pumpAndSettle();
    }

    await hit('确认发送');
    await replies(2);
    await t.enterText(find.byType(TextField), '下一题');
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('发送'));
    for (var i = 0; i < 100 && calls.length < 3; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(
      calls
          .map((r) => jsonDecode(utf8.decode(r.bodyBytes))['messages'])
          .toList(),
      [
        for (final text in ['描写春雨', '回答偏好：分步骤回答\n\n本次问题：\n如何整理书桌？', '下一题'])
          [
            {'role': 'user', 'content': text},
          ],
      ],
    );
    await replies(3);
    debugPrint('REVIEW_OK');
    await t.pumpAndSettle();
    Future<void> sendText(String value) async {
      await t.enterText(find.byType(TextField), value);
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('发送'));
      await t.pumpAndSettle();
    }

    await sendText('仅本机照片');
    await see('可能含有');
    await hit('引用回复');
    await sendText('我的血压120');
    await see('可能含有');
    for (final label in [family, '本人']) {
      await t.tap(find.byTooltip('切换家庭范围'));
      await hit(label);
      expect(
        t.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
      expect(find.byTooltip('取消引用'), findsNothing);
      if (label == family) {
        await t.enterText(find.byType(TextField), '核对账本');
        await t.pumpAndSettle();
        await t.tap(find.byTooltip('附加内容'));
        await hit('家庭账本');
        await see('无法按当前家庭核实');
        expect(calls, hasLength(3));
      }
    }
    expect(calls, hasLength(3));
    await t.enterText(find.byType(TextField), '换号前草稿');
    await repo.signOut();
    await testAccount(
      repo,
      Platform.isIOS ? '13900149802' : '13900149803',
      '虚构小雨',
    );
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpAndSettle();
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await hit('我的助手');
    await see('选择模型');
    expect(find.text('换号前草稿'), findsNothing);
    await hit('选择模型');
    await hit('自定义对话模型 · 硅基流动');
    await t.enterText(
      find.byType(TextField).at(find.byType(TextField).evaluate().length - 2),
      'fixture/demo',
    );
    await t.enterText(find.byType(TextField).last, 'sk-second-fixture');
    await Scrollable.ensureVisible(t.element(check), alignment: 0.5);
    await t.pumpAndSettle();
    await t.tap(check);
    await hit('保存并使用');
    await see('demo');
    await sendText('描写秋风');
    await see('引用回复');
    expect(calls, hasLength(4));
    expect(
      calls.last.headers['Authorization'] == 'Bearer sk-second-fixture',
      isTrue,
    );
    await repo.signOut();
    await testAccount(
      repo,
      Platform.isIOS ? '13900149700' : '13900149701',
      '虚构小禾',
    );
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpAndSettle();
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await hit('我的助手');
    await see('demo');
    await sendText('描写冬雪');
    await see('引用回复');
    expect(calls, hasLength(5));
    expect(
      calls.last.headers['Authorization'] == 'Bearer sk-replaced-fixture',
      isTrue,
    );
    for (final r in calls.skip(3)) {
      expect(jsonDecode(utf8.decode(r.bodyBytes))['messages'], [
        {'role': 'user', 'content': r == calls.last ? '描写冬雪' : '描写秋风'},
      ]);
    }
    await t.tap(find.byTooltip('AI 使用中心'));
    await see('调用 4 次 · Token 48');
    await see('本人逐次确认');
    await see('费用估算 · 未知');
    Future<void> policy(String limit) async {
      await hit('月度预算与提醒');
      for (final (i, v) in [limit, '0.01', '10', '10'].indexed) {
        final f = find.byKey(ValueKey('monthly-$i'));
        await Scrollable.ensureVisible(t.element(f), alignment: 0.5);
        await t.pumpAndSettle();
        await t.enterText(f, v);
      }
      await hit('保存月度预算');
      await see('已保存月度预算');
      await t.tap(find.byType(BackButton).hitTestable());
      await t.pumpAndSettle();
    }

    await policy('1');
    await sendText('描写山林');
    await see('达到提醒金额');
    await hit('取消');
    expect(calls, hasLength(5));
    await t.tap(find.byTooltip('AI 使用中心'));
    await policy('0.01');
    await sendText('描写山林');
    await see('预计超出月度预算');
    expect(calls, hasLength(5));
    await t.tap(find.byTooltip('AI 使用中心'));
    await policy('1');
    await sendText('写一首小诗');
    await see('达到提醒金额');
    await hit('关闭外部 AI');
    await see('已关闭外部 AI');
    expect(calls, hasLength(5));
    await hit('选择模型');
    await see('已保存在本机');
    await hit('保存并使用');
    await see('demo');
    delay = Completer<void>();
    await sendText('描写初雪');
    await see('达到提醒金额');
    await hit('确认本次调用');
    for (var i = 0; i < 100 && calls.length < 6; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(calls, hasLength(6));
    await t.tap(find.byTooltip('AI 使用中心'));
    await hit('关闭外部 AI');
    await see('已关闭外部 AI');
    delay.complete();
    await t.pumpAndSettle();
    expect(find.text('引用回复'), findsNothing);
    expect(calls, hasLength(6));
    debugPrint('DISABLE_OK');
    debugPrint('BUDGET_OK');
    debugPrint('USAGE_OK');
    debugPrint('SCOPE_OK');
    debugPrint('CHANGE_OK');
  });
}

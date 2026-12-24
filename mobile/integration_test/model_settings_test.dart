import 'accounts.dart';

import 'package:uuid/uuid.dart';

import 'dart:io';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:yangyang/features/chat_service.dart';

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
    final calls = <http.Request>[];
    addTearDown(link.close);
    final c = ProviderContainer(
      overrides: [
        chatClientFactory.overrideWithValue(
          () => MockClient((request) async {
            calls.add(request);
            return http.Response.bytes(
              utf8.encode(
                jsonEncode({
                  'usage': {'prompt_tokens': 8, 'completion_tokens': 4},
                  'choices': [
                    {
                      'message': {'content': '模拟回复成功'},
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

    const restore = bool.fromEnvironment('RESTORE');
    late String family;
    if (!restore) {
      await testAccount(
        repo,
        Platform.isIOS ? '13900149700' : '13900149701',
        '虚构小禾',
      );
      final api = ApiClient(link);
      final homes = await repo.authenticated((a, t) => a.myRosters(t));
      if (homes.items.isEmpty) {
        final peer = await testSession(
          api,
          Platform.isIOS ? '13900149900' : '13900149901',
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
    await hit('我的助手');
    if (restore) {
      await see("demo");
      await t.tap(find.byTooltip("AI 使用中心"));
      await see("调用 4 次 · Token 48");
      await see("每月 ¥0.01");
      await t.pumpAndSettle();
      await t.tap(find.byType(BackButton).hitTestable());
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), '描写山林');
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('发送'));
      await see('预计超出月度预算');
      expect(calls, isEmpty);
      await hit('demo');
      await hit('删除本机密钥');
      await hit('取消');
      await hit('删除本机密钥');
      await hit('确认删除');
      await see('选择模型');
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
    debugPrint('BUDGET_OK');
    debugPrint('USAGE_OK');
    debugPrint('SCOPE_OK');
    debugPrint('CHANGE_OK');
  });
}

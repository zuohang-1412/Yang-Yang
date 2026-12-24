import 'package:yangyang/features/diary_store.dart' show bagPlan, emptyPlan;
import 'package:yangyang/features/preparation_record.dart';
import 'package:flutter/services.dart' show MethodChannel;

import 'package:yangyang/api/client.g.dart' hide Archive;
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Link extends Transport {
  final drafts = <Map<String, dynamic>>[];
  bool leaked = false;
  bool offline = false;

  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (RegExp(
      '虚构资料准备|手册私密|日历私密|iVBORw0K|虚构资料报告|隐私来源|2032-02|虚构资料小风筝|虚构温度计|周期|推测|附件|2024-04|2024-05|checks|remind|虚构书信小风筝|preparing|pregnant|备孕|孕期|经期|2024-02|2024-03|胎动|宫缩|movement|contraction|2023-12',
    ).hasMatch('$path $body')) {
      leaked = true;
      fail('意外外发个人选择');
    }
    if (body != null &&
        body.containsKey('nonce') &&
        body.containsKey('recipient')) {
      final keys = body.keys.toList()..sort();
      if (keys.join(',') != 'nonce,owner,place,recipient,start,token') {
        leaked = true;
        throw StateError('非预期字段');
      }
      drafts.add(body);
    }
    if (offline) throw const ApiFailure('network');

    return super.send(method, path, body: body, token: token);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('只提取陪同时间', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = _Link();
    addTearDown(link.close);
    final c = ProviderContainer(
      overrides: [
        identityProvider.overrideWithValue(
          IdentityRepository(ApiClient(link), vault),
        ),
      ],
    );
    addTearDown(c.dispose);
    final repo = c.read(identityProvider);
    Future<void> hit(String label) async {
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

    const mode = String.fromEnvironment('MODE', defaultValue: 'start');
    const restore = mode != 'start';
    const reminders = MethodChannel('yangyang/reminders');
    final messenger = t.binding.defaultBinaryMessenger;
    var notifications = 0;
    messenger.setMockMethodCallHandler(reminders, (call) async {
      if (call.method.startsWith('show')) notifications++;
      return call.method == 'authorized' ? true : null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(reminders, null);
      expect(notifications, 0);
    });

    addTearDown(() => expect(link.leaked, isFalse));
    const n = int.fromEnvironment('PAIR');
    expect(n, inInclusiveRange(9300, 9318));
    Future<void> login(int id) async {
      await repo.login('1390000$id', 'fictional-test-$id');
    }

    if (!restore) {
      await login(n + 1);
      final account = (await repo.diaryOwner())!;
      final version = IdentityRepository.sessionRevision.value;
      await repo.personalStage(
        account,
        version,
        select: PersonalStage.preparing,
      );
      await repo.personalStage(
        account,
        version,
        select: PersonalStage.pregnant,
      );
      await bagPlan(
        account,
        () async => await repo.diaryOwner() == account,
        expected: emptyPlan,
        save: (
          season: '冬',
          hospital: '虚构资料准备医院',
          family: '虚构资料准备分工',
          names: '虚构资料准备名字',
        ),
      );
      await repo.letters(
        account,
        version,
        expected: [],
        body: '虚构资料准备信件',
        active: () => true,
      );
      Future<String> guide({
        String? expected,
        String? base,
        String? subject,
      }) async => (await repo.weekBook(
        account,
        version,
        active: () => true,
        expected: expected,
        base: base,
        note: subject == null
            ? null
            : (subject: subject, date: '2024-03-07', text: '虚构资料手册私密$subject'),
      )).version;
      final first = await guide(expected: await guide(), base: '2024-02-29');
      await guide(
        expected: await guide(expected: first, subject: 'A'),
        subject: 'B',
      );
      final reports = await repo.preparation(
        account,
        version,
        active: () => true,
        report: true,
      );
      await repo.preparation(
        account,
        version,
        active: () => true,
        report: true,
        expected: reports.version,
        record: PreparationRecord(
          ['虚构资料核对私密', '', '', '', '', '', ''],
          'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAUklEQVR4nO3PMQ0AAAgDMLQgDv8OhgQuviY10Mr0q568KgEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQGBywK9kHFpfO54dgAAAABJRU5ErkJggg==',
          rows: [
            ['隐私来源核对', '0.070', 'mg'],
          ],
        ),
      );
      await repo.personalStage(
        account,
        version,
        select: PersonalStage.preparing,
      );
      final health = await repo.healthLog(account, version, active: () => true);
      await repo.healthLog(
        account,
        version,
        active: () => true,
        expected: health.version,
        date: '2024-02-29',
        notes: ['虚构资料日历私密', '日历私密睡眠', '日历私密就诊'],
      );
      final empty = await repo.preparation(
        account,
        version,
        active: () => true,
      );
      await repo.preparation(
        account,
        version,
        active: () => true,
        expected: empty.version,
        record: PreparationRecord(
          ['虚构资料报告', '隐私来源项目', '0.070', 'mg', '隐私来源', '2032-02-29', '隐私来源笔记'],
          'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAUklEQVR4nO3PMQ0AAAgDMLQgDv8OhgQuviY10Mr0q568KgEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQGBywK9kHFpfO54dgAAAABJRU5ErkJggg==',
        ),
      );
    }
    link.offline = restore;
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await see('小家 · 个人工具');
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 2));
    await hit('小家 · 个人工具');
    final now = DateTime.now();
    final day = DateTime(
      now.year,
      now.month,
      now.day + 1,
    ).toString().substring(0, 10);
    final check = '$day 15:30';
    final leave = '$day 14:00';
    if (!restore) {
      await hit('启用个人经期记录');
      for (final date in ['2024-01-31', '2024-02-29', '2024-03-31']) {
        await t.enterText(find.byType(TextField).first, date);
        await hit('保存记录');
        await see('$date 至');
      }
      await hit('开启预测');
      await see('估算范围 · 2024-04-29 至 2024-05-01');
      await t.enterText(find.byKey(const ValueKey('cycle0')), '2024-02-29');
      await t.enterText(find.byKey(const ValueKey('cycle5')), '虚构资料小风筝');
      await hit('保存观察');
      await see('情绪 虚构资料小风筝');
      await hit('选择孕期');
      await hit('个人日历 · 检查日');
      await see('尚未记录检查日');
      final input = find.byKey(const ValueKey('checkTime'));
      await t.enterText(input, day);
      await hit('保存检查日');
      await see('填写未来');
      await t.enterText(input, '$day 15:00');
      await hit('保存检查日');
      await hit('改时间');
      await t.enterText(input, check);
      await hit('保存改期');
      await hit('开启检查前一天提醒（仅在个人工具内）');
      await see('明天有检查');
      await hit('关闭检查前一天提醒');
      expect(find.textContaining('明天有检查'), findsNothing);
      await hit('开启检查前一天提醒（仅在个人工具内）');
      await see('明天有检查');
      return;
    }
    await see('明天有检查');
    Navigator.of(t.element(find.text('个人工具'))).pop();
    await t.pumpAndSettle();
    link.offline = false;
    await hit('重新连接');
    Future<void> calendar() async {
      await hit('待办');
      await hit('家庭日程与指派');
      await hit('共享日历');
      await hit('陪同任务');
    }

    await calendar();
    await hit('预览陪同邀请');
    await see('请选择陪同人');
    Future<void> preview() async {
      await hit('从个人日历选择时间');
      await hit('检查 · $check');
      final chip = find
          .byType(ChoiceChip)
          .evaluate()
          .map((e) => e.widget as ChoiceChip)
          .where(
            (w) =>
                w.label is Text &&
                ((w.label as Text).data ?? '').startsWith('陪同人 ·'),
          )
          .single;
      expect((chip.label as Text).data, contains('家人$n '));
      await hit((chip.label as Text).data!);
      final time = find.byKey(const ValueKey('departureTime'));
      expect(t.widget<TextField>(time).controller!.text, check);
      await t.enterText(time, '$day 16:00');
      await t.enterText(find.byKey(const ValueKey('departurePlace')), '北门');
      await hit('预览陪同邀请');
      await see('出发时间不能晚于检查时间');
      await t.enterText(time, leave);
      await hit('预览陪同邀请');
      await see('仅发给');
      expect(find.textContaining(check), findsNothing);
    }

    await preview();
    final owner = (await repo.diaryOwner())!;
    final revision = IdentityRepository.sessionRevision.value;
    await repo.personalStage(owner, revision, select: PersonalStage.off);
    expect(
      (await repo.checks(
        owner,
        revision,
        history: true,
        active: () => true,
      )).times,
      [check],
    );
    await repo.personalStage(owner, revision, select: PersonalStage.pregnant);
    expect(
      (await repo.checks(owner, revision, active: () => true)).remind,
      isFalse,
    );
    await hit('确认发送陪同邀请');
    await see('请联网刷新');
    await hit('刷新陪同任务');
    expect(find.textContaining('发出 · 等待接受'), findsNothing);
    await preview();
    await hit('确认发送陪同邀请');
    await see('发出 · 等待接受');
    expect(link.drafts.length, 3);
    for (final body in link.drafts) {
      expect(body['start'], DateTime.parse(leave).millisecondsSinceEpoch);
      expect(body['place'], '北门');
    }
    await hit('从个人日历选择时间');
    await hit('检查 · $check');
    IdentityRepository.receiptScope.value++;
    await t.pumpAndSettle();
    expect(find.textContaining(check), findsNothing);
    expect(find.byKey(const ValueKey('departureTime')), findsNothing);
    await hit('陪同任务');
    await see('发出 · 等待接受');
    await hit('刷新陪同任务');
    await see('北门');
    await hit('从个人日历选择时间');
    await see('检查 · $check');
    await hit('清空并手填');
    expect(
      t
          .widget<TextField>(find.byKey(const ValueKey('departureTime')))
          .controller!
          .text,
      isEmpty,
    );
    await t.pumpWidget(const SizedBox.shrink());
    await login(n);
    await t.pumpWidget(
      ProviderScope(
        overrides: [identityProvider.overrideWithValue(repo)],
        child: const YangYangApp(),
      ),
    );
    await see('小家 · 个人工具');
    await t.pumpAndSettle();
    for (final hidden in ['手册私密', '日历私密', '备孕', '围绝经', '孕期', '经期', '虚构资料']) {
      expect(find.textContaining(hidden, skipOffstage: false), findsNothing);
    }
    await calendar();
    await see('收到 · 等待接受');
    await see(leave);
    await hit('接受陪同');
    await see('收到 · 已约好');
    await hit('从个人日历选择时间');
    await see('没有可用');
    final search = find.byWidgetPredicate(
      (w) => w is TextField && w.decoration?.labelText == '在当前范围查标题',
    );
    await t.enterText(search, '虚构资料');
    await hit('搜索');
    for (final hidden in [
      check,
      '手册私密',
      '日历私密',
      '虚构资料准备',
      '虚构资料小风筝',
      '隐私来源',
      '2032-02',
      '周期',
      '2024-04',
      '2024-05',
      '附件',
      '经期',
      '孕期',
      '检查日',
      '报告',
    ]) {
      expect(find.textContaining(hidden), findsNothing);
    }
    await t.pumpWidget(const SizedBox.shrink());
  });
}

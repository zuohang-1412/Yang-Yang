import 'dart:io';

import 'package:flutter/services.dart' show MethodChannel;

import 'package:uuid/uuid.dart';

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
      '虚构书信小风筝|preparing|pregnant|备孕|孕期|经期|2024-02|2024-03|胎动|宫缩|movement|contraction|2023-12',
    ).hasMatch('$path $body')) {
      leaked = true;
      fail('意外外发个人选择');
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
  testWidgets('暂停与逐项确认', (t) async {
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
    final n = int.fromEnvironment(
      'PAIR',
      defaultValue: Platform.isIOS ? 9188 : 9186,
    );
    Future<void> login(int id) async {
      await repo.login('1390000$id', 'fictional-test-$id');
    }

    if (!restore) await login(n + 1);
    link.offline = restore;
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await see('小家 · 个人工具');
    await hit('小家 · 个人工具');
    const message = '虚构书信小风筝';
    if (!restore) {
      await hit('启用个人经期记录');
      await see('暂无记录');
      await t.enterText(find.byType(TextField).first, '2024-02-29');
      await hit('保存记录');
      await see('未填结束日');
      await hit('选择孕期');
      await hit('开始胎动计时');
      await hit('宫缩');
      await hit('开始宫缩计时');
      await hit('给未来的宝宝写信');
      await see('还没有保存的信');
      await t.enterText(find.byType(TextField).first, message);
      await hit('保存新信');
      await hit('开启回看提醒（仅在个人工具内）');
      await see('有空时读读自己的信');
    }
    final peer = Transport();
    addTearDown(peer.close);
    final api = ApiClient(peer);
    final session = await api.login(
      PasswordLogin(
        phone: '1390000$n',
        password: 'fictional-test-$n',
        device: Platform.operatingSystem,
      ),
    );
    final recipient = (await api.readCalendar(
      const CalendarSearch(query: ''),
      session.token,
    )).items.single.selfRef;
    Future<List<DepartureCard>> tasks([
      String action = 'read',
      String token = '',
    ]) async => (await api.departureTasks(
      ScheduleRequest(owner: recipient, action: action, token: token),
      session.token,
    )).cards;
    Future<CalendarHome> mine() async => (await repo.authenticated(
      (a, t) => a.readCalendar(const CalendarSearch(query: ''), t),
    )).items.single;
    if (!restore) {
      final owner = (await mine()).selfRef;
      for (final place in ['北门', '南门', '东门', '西门']) {
        final nonce = const Uuid().v4();
        final start = DateTime.now()
            .add(const Duration(days: 2))
            .millisecondsSinceEpoch;
        Future<DepartureCard> invite(String token) => repo.authenticated(
          (a, t) => a.departurePreview(
            DepartureDraft(
              owner: owner,
              recipient: recipient,
              nonce: nonce,
              start: start,
              place: place,
              token: token,
            ),
            t,
          ),
        );
        final sent = await invite((await invite('')).token);
        if (place == '北门' || place == '南门') await tasks('accept', sent.token);
      }
      link.offline = true;
      await hit('暂停并关闭入口');
    }
    await see('入口已关闭');
    await hit('只读查看原记录');
    await see(message);
    await see('2024-02-29');
    expect(find.textContaining('未记结束'), findsNWidgets(3));
    expect(find.textContaining('有空时'), findsNothing);
    await hit('收起原记录');
    await hit('联网核对我发出的陪同');
    await see('未能核实安排');
    expect((await tasks()).length, 4);
    if (!restore) return;
    Navigator.of(t.element(find.text('入口已关闭'))).pop();
    await t.pumpAndSettle();
    link.offline = false;
    await hit('重新连接');
    await hit('小家 · 个人工具');
    await see('入口已关闭');
    final h = await mine();
    Future<void> review() async {
      await hit('联网核对我发出的陪同');
      await hit('核对 · ${h.name} · ${h.selfRef.substring(0, 8)}');
      await see('当前家庭');
    }

    await review();
    final west = (await tasks()).singleWhere((e) => e.place == '西门');
    await hit('撤回邀请');
    await tasks('accept', west.token);
    await hit('确认撤回邀请');
    await see('未能核实安排');
    expect(
      (await tasks()).singleWhere((e) => e.token == west.token).state,
      'accepted',
    );
    await review();
    await hit('取消陪同');
    await tasks('cancel', west.token);
    await hit('确认取消陪同');
    await see('未能核实安排');
    await review();
    await hit('撤回邀请');
    link.offline = true;
    await hit('确认撤回邀请');
    await see('未能核实安排');
    link.offline = false;
    await review();
    await hit('撤回邀请');
    await hit('确认撤回邀请');
    await see('已撤回这份邀请');
    await hit('取消陪同');
    await hit('确认取消陪同');
    await see('已取消这次陪同');
    await hit('保留这项');
    await see('本次已选保留');
    expect(
      (await tasks()).singleWhere((e) => e.state == 'accepted').place,
      '北门',
    );
    IdentityRepository.receiptScope.value++;
    await t.pumpAndSettle();
    await see('请返回后重新打开');
    expect(find.textContaining('北门'), findsNothing);
    await t.pumpWidget(const SizedBox.shrink());
    await login(n);
    await t.pumpWidget(
      ProviderScope(
        overrides: [identityProvider.overrideWithValue(repo)],
        child: const YangYangApp(),
      ),
    );
    await hit('待办');
    await hit('家庭日程与指派');
    await hit('共享日历');
    await hit('陪同任务');
    await see('收到 · 已撤回');
    await see('收到 · 已取消');
    await see('北门');
    expect(find.textContaining('安排变更'), findsNWidgets(3));
    for (final text in [message, '孕期', '南门', '西门', '东门', '2024-02-29']) {
      expect(find.textContaining(text), findsNothing);
    }
    await t.pumpWidget(const SizedBox.shrink());
  });
}

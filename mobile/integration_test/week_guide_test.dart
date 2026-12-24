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
      '隐私样例|iVBORw0K|2032-02|虚构提醒|2024-04|2024-05|虚构温度计|周期|2024-01|remind|虚构书信小风筝|preparing|pregnant|备孕|孕期|经期|2024-02|2024-03|胎动|宫缩|movement|contraction|2023-12',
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
  testWidgets('孕周手册', (t) async {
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
    expect(n, inInclusiveRange(9500, 9518));
    Future<void> login(int id) async {
      await repo.register('1390000$id', 'fictional-test-$id', '虚构小禾');
    }

    if (!restore) await login(n + 1);
    link.offline = restore;
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await see('小家 · 个人工具');
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 2));
    await hit('小家 · 个人工具');

    Future<void> enter(String id, String value) async {
      await t.enterText(find.byKey(ValueKey(id)), value);
      await t.pumpAndSettle();
    }

    if (!restore) await hit('选择孕期');
    await hit('孕周手册');
    await enter('guideDate', '2024-03-07');
    if (!restore) {
      await enter('guideBase', '2024-02-29');
      await hit('预览日期影响');
      await see('1 周 0 天');
      await hit('确认基准日期');
      await see('发育时间图');
      await enter('guideNote', '隐私样例甲');
      await hit('查看对象 B');
      await see('切换前');
      await hit('保存对象 A 笔记');
      await hit('查看对象 B');
      expect(find.textContaining('隐私样例甲'), findsNothing);
      await enter('guideNote', '隐私样例乙');
      await hit('保存对象 B 笔记');
      await enter('guideBase', '2024-03-01');
      await hit('预览日期影响');
      await see('0 周 6 天');
      await hit('取消调整');
      await see('当前基准 2024-02-29');
      await enter('guideBase', '2024-03-01');
      await hit('预览日期影响');
      await hit('确认基准日期');
      await see('当前基准 2024-03-01');
      await see('原基准 2024-02-29');
      return;
    }
    await see('当前基准 2024-03-01');
    await see('隐私样例甲');
    expect(find.textContaining('隐私样例乙'), findsNothing);
    await hit('查看对象 B');
    await see('隐私样例乙');
    expect(find.textContaining('隐私样例甲'), findsNothing);
    await enter('guideDate', '2024-12-06');
    await see('超出图文范围');
    expect(find.textContaining('发育时间图'), findsNothing);
    await hit('暂停并关闭入口');
    await see('入口已关闭');
    expect(find.textContaining('隐私样例'), findsNothing);
    Navigator.of(t.element(find.text('入口已关闭'))).pop();
    await t.pumpAndSettle();
    link.offline = false;
    await hit('重新连接');
    await hit('小家 · 个人工具');
    await see('入口已关闭');
    expect(find.text('孕周手册'), findsNothing);
    await hit('选择孕期');
    await hit('孕周手册');
    await see('隐私样例甲');
  });
}

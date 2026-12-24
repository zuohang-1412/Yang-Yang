import 'package:share_plus/share_plus.dart';

import 'dart:io';
import 'dart:convert';

import 'package:yangyang/features/cycle_privacy.dart';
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
      '虚构提醒|2024-04|2024-05|虚构温度计|周期|2024-01|remind|虚构书信小风筝|preparing|pregnant|备孕|孕期|经期|2024-02|2024-03|胎动|宫缩|movement|contraction|2023-12',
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
  testWidgets('个人周期趋势', (t) async {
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
    expect(n, inInclusiveRange(9400, 9418));
    Future<void> login(int id) async {
      await repo.login('1390000$id', 'fictional-test-$id');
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

    Future<void> enter(int i, String value) async {
      await t.enterText(find.byKey(ValueKey('cycle$i')), value);
    }

    if (!restore) {
      await hit('启用个人经期记录');
      for (final d in ['2024-01-31', '2024-02-29', '2024-03-31']) {
        await t.enterText(find.byType(TextField).first, d);
        await hit('保存记录');
        await see('$d 至');
      }
      await see('29 天');
      await see('31 天');
      await hit('开启预测');
      await see('估算范围 · 2024-04-29 至 2024-05-01');
      await hit('更正或补记结束');
      await t.enterText(find.byType(TextField).first, '2024-01-30');
      await hit('保存更正');
      await see('估算范围 · 2024-04-30 至 2024-05-01');
      await hit('删除记录');
      await hit('确认删除');
      await see('资料不足，暂无估算');
      expect(find.textContaining('估算范围'), findsNothing);
      await t.enterText(find.byType(TextField).first, '2024-01-31');
      await hit('保存记录');
      await see('估算范围 · 2024-04-29 至 2024-05-01');
      final today = DateTime.now().toIso8601String().substring(0, 10);
      final cell = find.byKey(ValueKey('diary$today'));
      await Scrollable.ensureVisible(t.element(cell), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(cell);
      await t.pumpAndSettle();
      await see('$today · 未记观察');
      await enter(1, '少');
      await hit('保存观察');
      await see('$today · 实记观察');
      await Scrollable.ensureVisible(t.element(cell), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(cell);
      await t.pumpAndSettle();
      await see('疼痛 未记');
      await enter(5, '平静');
      await hit('保存观察更正');
      await see('情绪 平静');
      await hit('删除观察');
      await hit('确认删除观察');
      await see('$today · 未记观察');
      await enter(0, '2024-02-29');
      await enter(3, '36.52');
      await enter(7, '虚构温度计');
      await hit('标记漏记');
      await hit('保存观察');
      await see('资料不足，暂无估算');
      await hit('更正观察');
      await hit('已标漏记 · 点此取消');
      await hit('保存观察更正');
      await see('估算范围 · 2024-04-29 至 2024-05-01');
      Future<void> remind() async {
        await t.enterText(find.byKey(const ValueKey('提醒名称')), '虚构提醒');
        await t.enterText(find.byKey(const ValueKey('每天时间 HH:mm')), '00:00');
        await hit('保存每日提醒');
        await see('今日提醒 · 00:00 虚构提醒');
      }

      await remind();
      await hit('关闭每日提醒');
      await see('来源 虚构温度计');
      await remind();
      File? actual;
      String? content;
      var attempts = 0;
      File? copy;
      final names = <String>{};
      cycleDelivery = (file) async {
        actual = file;
        content = await file.readAsString();
        final name = file.uri.pathSegments.last;
        names.add(name);
        final cache = await Directory('${file.parent.parent.path}/share_plus')
            .create();
        copy = await file.copy('${cache.path}/$name');
        attempts++;
        if (attempts == 1) throw StateError('模拟失败');
        if (attempts == 2) return ShareResult('', ShareResultStatus.dismissed);
        return ShareResult('', ShareResultStatus.success);
      };
      addTearDown(() => cycleDelivery = null);
      for (final (index, action) in ['取消导出', '确认导出', '确认导出', '确认导出'].indexed) {
        await hit('私密导出');
        await hit('2024-02-29');
        await hit('体温（℃）');
        await hit('预览所选实记');
        await see('核对 JSON 文件');
        await hit(action);
        if (action == '取消导出') {
          expect(actual, isNull);
          continue;
        }
        await see(['导出未确认', '已取消导出', '请在所选位置'][index - 1]);
        expect(jsonDecode(content!), {
          '2024-02-29': {'体温（℃）': '36.52'},
        });
        expect(await actual!.exists(), isFalse);
        actual = null;
        content = null;
        expect(names, hasLength(attempts));
        expect(await copy!.exists(), attempts == 3);
        if (attempts == 3) await copy!.delete();
      }
      await hit('关闭预测');
      await see('下次开始日估算 · 已关闭');
      return;
    }
    if (mode == 'restore') {
      await see('今日提醒 · 00:00 虚构提醒');
      await see('下次开始日估算 · 已关闭');
      await see('来源 虚构温度计');
      await hit('开启预测');
      await see('估算范围 · 2024-04-29 至 2024-05-01');
      await hit('暂停并关闭入口');
    }
    await see('入口已关闭');
    await hit('只读查看原记录');
    await see('2024-02-29');
    expect(find.textContaining('估算范围'), findsNothing);
    Navigator.of(t.element(find.text('入口已关闭'))).pop();
    await t.pumpAndSettle();
    link.offline = false;
    await hit('重新连接');
    await hit('小家 · 个人工具');
    await see('入口已关闭');
    if (mode == 'restore') return;
    await hit('启用个人经期记录');
    await see('下次开始日估算 · 已关闭');
    await see('来源 虚构温度计');
    expect(find.textContaining('虚构提醒'), findsNothing);
    await hit('删除观察');
    await hit('确认删除观察');
    await t.pumpAndSettle();
    expect(find.textContaining('虚构温度计'), findsNothing);
    await see('29 天');
    IdentityRepository.receiptScope.value++;
    await t.pumpAndSettle();
    await see('请返回后重新打开');
    expect(find.textContaining('29 天'), findsNothing);
  });
}

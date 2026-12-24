import 'dart:convert';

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
  testWidgets('本人备孕资料夹', (t) async {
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
    const png =
        'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAUklEQVR4nO3PMQ0AAAgDMLQgDv8OhgQuviY10Mr0q568KgEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQGBywK9kHFpfO54dgAAAABJRU5ErkJggg==';
    var notifications = 0;
    messenger.setMockMethodCallHandler(reminders, (call) async {
      if (call.method == 'journalPhoto') return base64Decode(png);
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

    Future<void> enter(int i, String value) async {
      await t.enterText(find.byKey(ValueKey('prep$i')), value);
    }

    await hit('长期个人健康日历');
    if (!restore) {
      await hit('新增一天');
      for (final (i, value) in [
        '2024-02-29',
        '隐私样例感受',
        '隐私样例睡眠',
        '隐私样例就诊',
      ].indexed) {
        await t.enterText(find.byKey(ValueKey('health$i')), value);
      }
      await hit('保存当天记录');
      await hit('2024-02-29');
      await hit('更正当天记录');
      await t.enterText(find.byKey(const ValueKey('health2')), '隐私样例睡眠更正');
      await hit('保存当天记录');
    }
    await hit('2024-02-29');
    await see('隐私样例睡眠更正');
    await see('隐私样例感受');
    await see('隐私样例就诊');
    await hit('收起长期日历');
    if (!restore) await hit('选择备孕');
    await see('当前入口 · 备孕');
    await hit('打开资料夹');
    if (!restore) {
      await hit('添加资料');
      const values = [
        '隐私样例问题',
        '隐私样例项目',
        '0.070',
        'mg',
        '隐私样例来源',
        '2032-02-29',
        '隐私样例笔记',
      ];
      for (var i = 0; i < values.length; i++) {
        await enter(i, values[i]);
      }
      await hit('选择原报告');
      await hit('重新核对并继续填写');
      await hit('保存资料');
      await see('已保存到本机');
      for (final value in values) {
        await see(value);
      }
      await hit('更正资料');
      await enter(6, '隐私样例改后');
      await hit('保存资料');
      await see('隐私样例改后');
      return;
    }
    await see('隐私样例改后');
    await hit('查看原报告');
    final owner = (await repo.diaryOwner())!;
    final folder = await repo.preparation(
      owner,
      IdentityRepository.sessionRevision.value,
      active: () => true,
    );
    expect(folder.records.single.image, png);
    expect(
      t
          .widgetList<RawImage>(find.byType(RawImage))
          .any((w) => w.image?.width == 64),
      isTrue,
    );
    await hit('暂停并关闭入口');
    await see('入口已关闭');
    expect(find.textContaining('隐私样例'), findsNothing);
    Navigator.of(t.element(find.text('入口已关闭'))).pop();
    await t.pumpAndSettle();
    link.offline = false;
    await hit('重新连接');
    await hit('小家 · 个人工具');
    await see('入口已关闭');
    await hit('长期个人健康日历');
    await hit('2024-02-29');
    await see('隐私样例睡眠更正');
    await hit('删除当天记录');
    await hit('确认删除当天记录');
    await see('还没有个人健康记录');
    await hit('选择备孕');
    await hit('打开资料夹');
    await see('隐私样例改后');
    await hit('删除资料');
    await hit('确认删除资料');
    await see('尚未添加资料');
    expect(
      (await repo.preparation(
        owner,
        IdentityRepository.sessionRevision.value,
        active: () => true,
      )).records,
      isEmpty,
    );
  });
}

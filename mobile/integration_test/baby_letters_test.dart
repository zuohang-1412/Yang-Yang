import 'accounts.dart';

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
  testWidgets('本人书信', (t) async {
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

    const phone = String.fromEnvironment('PHONE');
    if (!restore) await testAccount(repo, phone, '虚构作者');
    link.offline = restore;
    Future<void> launch() async {
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpWidget(
        UncontrolledProviderScope(container: c, child: const YangYangApp()),
      );
      await see('小家 · 个人工具');
      expect(find.textContaining('当前入口'), findsNothing);
      await hit('小家 · 个人工具');
    }

    await launch();

    const message = '虚构书信小风筝';
    Future<void> read() async {
      await see('第 1 封');
      await hit(t.widget<Text>(find.textContaining('第 1 封')).data!);
      await see(message);
      await see('仅自己可见');
    }

    if (!restore) {
      await hit('选择孕期');
      await hit('给未来的宝宝写信');
      await see('还没有保存的信');
      await t.enterText(find.byType(TextField).first, message);
      await hit('保存新信');
      await see('出生后选择孩子');
      await hit('出生后选择孩子');
      await see('暂无可关联');
      await hit('开启回看提醒（仅在个人工具内）');
      await see('有空时读读自己的信');
      await hit('暂停并关闭入口');
      await see('入口已关闭');
      expect(find.text(message), findsNothing);
      return;
    }
    await see('入口已关闭');
    await hit('私人书信');
    await read();
    Navigator.of(t.element(find.text('入口已关闭'))).pop();
    await t.pumpAndSettle();
    link.offline = false;
    await hit('重新连接');
    await hit('小家 · 个人工具');
    await see('入口已关闭');
    await hit('选择孕期');
    await hit('给未来的宝宝写信');
    await read();
    await see('开启回看提醒');
    await repo.authenticated((api, token) async {
      final consent = await api.checkSoloChild(token);
      await api.registerSoloChild(
        SoloChildRequest(
          consentId: consent.consentId,
          requestId: const Uuid().v4(),
          nickname: '虚构小满',
          parentRole: 'mother',
        ),
        token,
      );
    });
    await hit('出生后选择孩子');
    await see('虚构小满');
    await hit(t.widget<Text>(find.textContaining('虚构小满')).data!);
    await hit('我确认孩子已出生并关联此档案');
    await see('联网核对关联');
    await hit('联网核对关联');
    await see('虚构小满');
    await see(message);
    await see('仅自己可见');
    link.offline = true;
    await hit('联网核对关联');
    await see('未能核实状态');
    expect(find.textContaining('虚构小满'), findsNothing);
    await see(message);
    link.offline = false;
    IdentityRepository.receiptScope.value++;
    await t.pumpAndSettle();
    expect(find.text(message), findsNothing);
    await t.pumpWidget(const SizedBox.shrink());
    await repo.signOut();
    await testAccount(repo, '138${phone.substring(3)}', '虚构另一人');
    await launch();
    await hit('私人书信');
    await see('还没有保存的信');
  });
}

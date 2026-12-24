import 'accounts.dart';

import 'dart:io';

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
    if (offline) throw const ApiFailure('network');

    return super.send(method, path, body: body, token: token);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('本人登记实练', (t) async {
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

    const mode = String.fromEnvironment('MODE', defaultValue: 'start');
    if (mode == 'start') {
      await testAccount(
        repo,
        Platform.isIOS ? '13900149300' : '13900149301',
        '虚构小禾',
      );
    } else {
      link.offline = true;
    }
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await see('小家 · 运动');
    await hit('小家 · 运动');
    await hit('我已成年，查看本人计划');
    if (mode == 'start') await see('这天还没有计划');
    const summary = '散步 · 18:00–18:20 · 20 分钟';
    if (mode == 'start') {
      link.offline = true;
      await hit('手动安排一天');
      await hit('散步');
      await hit('选择开始时间');
      await hit('确定');
      await t.enterText(find.byType(TextField).last, '20');
      await hit('保存计划');
      await see(summary);
      await see('累计实练 0 分钟');
      await hit('登记实练');
      await hit('部分完成');
      await t.enterText(find.byType(TextField).first, '12');
      await t.enterText(find.byType(TextField).last, '走完很轻松');
      await hit('保存实练');
    }
    await see(summary);
    await see('部分完成 · 实练 12 分钟');
    await see('走完很轻松');
    await see('累计实练 12 分钟');
    expect(find.text('修改或改期'), findsNothing);
    await hit('更正实练');
    await hit('跳过');
    await hit('取消登记');
    await see('累计实练 12 分钟');
    if (mode != 'start') {
      await hit('更正实练');
      await hit('全部完成');
      await t.enterText(find.byType(TextField).first, '20');
      await hit('保存实练');
      await see('累计实练 20 分钟');
      await hit('更正实练');
      await hit('跳过');
      await hit('保存实练');
      await see('累计实练 0 分钟');
    }
  });
}

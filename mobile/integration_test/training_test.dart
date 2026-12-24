import 'accounts.dart';

import 'package:crypto/crypto.dart';
import 'package:http/testing.dart';
import 'package:yangyang/features/chat_service.dart';

import 'dart:io';
import 'dart:convert';

import 'package:yangyang/features/plan.dart';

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

void main() => trainingFlow(weekly: false);

void trainingFlow({required bool weekly}) {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets(weekly ? '回顾七天进展' : '本人登记实练', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = _Link();
    addTearDown(link.close);
    var modelCalls = 0;
    addTearDown(() => expect(modelCalls, 0));
    final c = ProviderContainer(
      overrides: [
        chatClientFactory.overrideWithValue(
          () => MockClient((_) async {
            modelCalls++;
            throw StateError('本机回顾禁止请求模型');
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

    const mode = String.fromEnvironment('MODE', defaultValue: 'start');
    late String owner;
    if (mode == 'start') {
      final account = await testAccount(
        repo,
        weekly
            ? (Platform.isIOS ? '13900149400' : '13900149401')
            : (Platform.isIOS ? '13900149300' : '13900149301'),
        '虚构小禾',
      );
      owner = account.profile.yangyangId;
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
      if (weekly) {
        await hit('回顾七天进展');
        await see('这七天还没有计划');
        await hit('返回日计划');
      }
      await hit('手动安排一天');
      await hit('散步');
      await hit('选择开始时间');
      await hit('确定');
      await t.enterText(find.byType(TextField).last, '20');
      await hit('保存计划');
      await see(summary);
      await see('累计实练 0 分钟');
      if (weekly) {
        // Seed only historical plans. The three outcomes are entered through the UI.
        final scope = IdentityRepository.sessionKey.replaceFirst(
          RegExp(r'\.session$'),
          '',
        );
        final key =
            '$scope.profile.${sha256.convert(utf8.encode(owner))}.plans';
        final rows = jsonDecode((await vault.read(key: key))!) as List;
        final now = DateTime.now();
        for (var i = 1; i <= 3; i++) {
          rows.add([
            planDay(DateTime(now.year, now.month, now.day - i)),
            '散步',
            1080,
            20,
          ]);
        }
        await vault.write(key: key, value: jsonEncode(rows));
      }
    }
    if (weekly) {
      final now = DateTime.now();
      String row(int i) =>
          '${planDay(DateTime(now.year, now.month, now.day - i))} · 散步';
      if (mode == 'start') {
        for (var i = 0; i < 3; i++) {
          await hit('回顾七天进展');
          await hit(row(i));
          await see(summary);
          await hit('登记实练');
          await hit(['全部完成', '部分完成', '跳过'][i]);
          if (i != 2) {
            await t.enterText(
              find.byType(TextField).first,
              i == 0 ? '20' : '12',
            );
          }
          await t.enterText(find.byType(TextField).last, '感受$i');
          await hit('保存实练');
          await see('感受$i');
        }
      }
      await hit('回顾七天进展');
      await see('训练进展小结');
      await see('上周暂无记录');
      expect(find.textContaining('感受0'), findsNothing);
      await see('七天实练 32 分钟');
      for (final o in Outcome.values) {
        await see('${o.label} 1 次');
      }
      await see('尚未登记');
      for (final i in [0, 2, 1]) {
        await hit(row(i));
        await see(summary);
        await see('感受$i');
        if (i == 1 && mode != 'start') {
          await hit('更正实练');
          await t.enterText(find.byType(TextField).first, '15');
          await hit('保存实练');
        }
        await hit('回顾七天进展');
      }
      await see(mode == 'start' ? '七天实练 32 分钟' : '七天实练 35 分钟');
      await see('部分完成 1 次');
      return;
    }
    if (mode == 'start') {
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

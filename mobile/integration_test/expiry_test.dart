import "package:yangyang/features/diary_store.dart";

import 'package:flutter/services.dart';

import 'accounts.dart';

import 'dart:io';

import 'package:yangyang/api/client.g.dart';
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
  testWidgets('R18 开封与保质期', (t) async {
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
      await t.pumpAndSettle();
      await t.pump(const Duration(milliseconds: 400));
      final f = find.text(label);
      for (var i = 0; i < 60 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(f, findsWidgets, reason: label);
      await Scrollable.ensureVisible(t.element(f.last), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(f.last);
      await t.pumpAndSettle();
    }

    const fixture = String.fromEnvironment('FIXTURE', defaultValue: '0');
    final base = Platform.isAndroid
        ? '13900340${fixture}1'
        : '13900340${fixture}2';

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

    Future<void> open(int? account) async {
      if (account != null) {
        await t.pumpWidget(const SizedBox.shrink());
        await t.pumpAndSettle();
        await repo.signOut();
        await testAccount(repo, '$base$account', '小树');
      }
      link.offline = true;
      await t.pumpWidget(
        UncontrolledProviderScope(container: c, child: const YangYangApp()),
      );
      await t.pumpAndSettle();

      link.offline = false;
      await hit('重新连接');
      await hit('待办');

      await hit('按位置找物品');
      await see('登记物品');
    }

    const cold = bool.fromEnvironment('READ_BACK');
    await open(cold ? null : 0);
    Future<void> type(String key, String value) async {
      final input = find.byKey(ValueKey(key));
      await Scrollable.ensureVisible(t.element(input), alignment: .5);
      await t.pumpAndSettle();
      await t.enterText(input, value);
      await t.pumpAndSettle();
    }

    final now = DateTime.now();
    String date(int delta) => DateTime(
      now.year,
      now.month,
      now.day + delta,
    ).toIso8601String().substring(0, 10);
    const channel = MethodChannel('yangyang/reminders');
    Future<void> delivered(String phase) async {
      final owner = (await repo.diaryOwner())!;
      final item = (await localInventory(owner, () async => true)).items.single;
      final alarm = stockAlarmKey(owner, item['batches'].single['id'], phase);
      for (var i = 0; i < 90; i++) {
        if ((await channel.invokeListMethod<String>('deliveredCards'))!
            .contains(alarm)) {
          if (const bool.fromEnvironment('NATIVE_TAP')) {
            debugPrint('等待系统通知点击 $phase');
            for (
              var j = 0;
              j < 160 && find.text('批次提醒').evaluate().isEmpty;
              j++
            ) {
              await t.pump(const Duration(seconds: 1));
            }
          } else {
            final messenger = t.binding.defaultBinaryMessenger;
            messenger.setMockMethodCallHandler(channel, (call) async {
              if (call.method == 'takeCardKey') {
                messenger.setMockMethodCallHandler(channel, null);
                return alarm;
              }
              return null;
            });
          }
          await see('批次提醒');
          await t.pumpAndSettle();
          await see('包装到期日');
          await see(phase == 'soon' ? '临期 · 还剩 1 天' : '已过期');
          Navigator.of(t.element(find.text('批次提醒'))).pop();
          await t.pumpAndSettle();
          return;
        }
        await t.pump(const Duration(seconds: 1));
      }
      fail('系统未收到 $phase');
    }

    if (!cold) {
      expect(await channel.invokeMethod<bool>('request'), true);
      for (final (i, v) in ['纸巾', '厅/柜', '3', '包'].indexed) {
        await type('item$i', v);
      }
      await hit('同时登记首批购入信息');
      await type('batch0', date(-10));
      await type('batch1', '3.00');
      await type('batch2', date(15));
      await hit('登记物品');
      await hit('纸巾');
      await see('暂不估算');
      await hit('开封与保质期 · 未开封 3');
      await type('openDate', date(-1));
      await type('life', '3');
      await hit('登记开封一件');
      await see('3 包');
      await hit('开封与保质期 · 未开封 2');
      await type('lead', '3');
      await hit('保存批次提醒');
      await see('临期 · 还剩 1 天');
      await delivered('soon');
      await hit('开封与保质期 · 未开封 2');
      await hit('${date(-1)} 开封 · 开封期限至 ${date(1)} · 撤销开封');
      expect(find.textContaining('临期 ·'), findsNothing);
      await hit('开封与保质期 · 未开封 3');
      await type('openDate', date(-3));
      await type('life', '3');
      await hit('登记开封一件');
      await see('已过期');
      await delivered('end');
      await hit('纸巾 · 第1批 · ${date(-10)} 购入 · 剩 3 包 · 已过期 · ${date(-1)}');
      await see('已定位到此批次');
      await hit('领用 1 包 · 第1批 · ${date(-10)}');
      await hit('确认领用');
      expect(find.textContaining('已过期'), findsNothing);
      await see('1 天领用 1');
      await hit('按剩余天数或未开封量补货');
      await type('days', '3');
      await hit('保存补货条件');
      await see('建议补 2 包');
      await type('floor', '3');
      await hit('保存下限');
      expect(find.textContaining('建议补 2 包'), findsOneWidget);
      await see('剩余 2 包');
    } else {
      await hit('纸巾');
      await see('建议补 2 包');
      await see('未开封 2');
      await open(1);
      expect(find.textContaining('纸巾'), findsNothing);
    }
  });
}

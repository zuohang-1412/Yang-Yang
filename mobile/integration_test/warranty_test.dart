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
  testWidgets('R19 单件档案', (t) async {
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
        ? '13900341${fixture}1'
        : '13900341${fixture}2';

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
    if (!cold) {
      expect(await channel.invokeMethod<bool>('request'), true);
      for (final (i, v) in ['台灯', '厅/柜', '1', '包'].indexed) {
        await type('item$i', v);
      }
      await hit('同时登记首批购入信息');
      await type('batch0', date(-10));
      await type('batch1', '3.00');
      await type('batch2', date(15));
      await hit('登记物品');
      await hit('台灯');
      await see('暂不估算');
      await hit('单件建档');
      await hit('位置 厅/柜');
      await type('unit-name', '白灯');
      await type('unit-manual', '合成手册');
      await type('unit-proof', '合成凭证');
      await type('unit-warranty', date(45));
      await type('unit-care', date(30));
      await type('unit-lead', '2');
      await hit('建档');
      Future<void> check(int? days) async {
        final owner = (await repo.diaryOwner())!;
        final batch = (await localInventory(
          owner,
          () async => true,
        )).items.single['batches'].single;
        final id = batch['units'].single['id'];
        final alarms = await channel.invokeMapMethod<String, int>(
          'cardReminders',
        );
        for (final phase in ['care', 'warranty']) {
          final due = alarms![stockAlarmKey(owner, id, phase)] ?? 0;
          if (days == null) {
            expect(due, 0);
          } else {
            expect(
              due,
              DateTime(
                now.year,
                now.month,
                now.day + (phase == 'care' ? days : 43),
                9,
              ).millisecondsSinceEpoch,
            );
          }
        }
      }

      await hit('白灯 · 在家');
      await check(28);
      await type('unit-care', date(35));
      await hit('保存');
      await hit('白灯 · 在家');
      await check(33);
      await type('unit-to', '卧室');
      await hit('移动单件');
      await hit('白灯 · 在家');
      await see('卧室');
      await check(33);
      await type('unit-who', '小树');
      await type('unit-date', date(1));
      await hit('借出');
      await hit('白灯 · 借出');
      await see('应还');
      await type('unit-date', date(0));
      await hit('归还');
      await hit('白灯 · 在家');
      await type('unit-note', '换线');
      await hit('维修');
      await hit('白灯 · 在家');
      await type('unit-who', '小花');
      await hit('转赠');
      await hit('确认转赠');
      await see('白灯 · 转赠');
      await check(null);
    } else {
      await hit('台灯');
      await hit('白灯 · 转赠');
      await see('换线');
      await see('购入 1 包');
      await see('合成凭证');
      await see('剩余 0 包');
      await open(1);
      expect(find.textContaining('台灯'), findsNothing);
    }
  });
}

import 'dart:convert';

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
  testWidgets('本机物品搜索与遮挡', (t) async {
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

    final base = Platform.isAndroid ? '1390014711' : '1390014720';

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

    Future<void> type(int i, String text) async {
      final f = find.byKey(ValueKey('item$i'));
      await Scrollable.ensureVisible(t.element(f), alignment: .5);
      await t.pumpAndSettle();
      await t.enterText(f, text);
      expect(t.widget<TextField>(f).controller!.text, text);
      await t.pumpAndSettle();
    }

    Future<void> fillBatch(String day, String price, String end) async {
      final values = ['2026-01-$day', price, '2026-01-$end', '1'];
      for (int i = 0; i < (day == '01' ? 3 : 4); i++) {
        final f = find.byKey(ValueKey('batch$i'));
        await Scrollable.ensureVisible(t.element(f), alignment: .5);
        await t.pumpAndSettle();
        await t.enterText(f, values[i]);
        await t.pumpAndSettle();
      }
    }

    Future<void> checkBatches({bool consumed = false}) async {
      if (consumed) {
        await see('第1批 · 2026-01-01 · 已领用 1 盒');
        await see('第1批 · 2026-01-01 · 剩余 0 盒');
        await see('第2批 · 2026-01-02 · 剩余 1 盒');
        await see('第1批 · 2026-01-01 · 已丢弃 1 盒 · 损耗 ¥6.00');
        expect(find.text('1 盒'), findsOneWidget);
      } else {
        await see('3 盒');
      }
      await see('2026-01-01 购入 2 盒');
      await see('单价 ¥6.00 · 2026-01-10 到期');
      await see('2026-01-02 购入 1 盒');
      await see('单价 ¥4.20 · 2026-01-12 到期');
      expect(find.textContaining('未分批'), findsNothing);
    }

    Future<void> add(
      String name,
      String location,
      String count, {
      bool photo = false,
    }) async {
      await type(0, name);
      await type(1, location);
      await type(2, count);
      await type(3, name == '酸奶' ? '盒' : '包');
      if (location == '冷藏上层') {
        await hit('同时登记首批购入信息');
        await fillBatch('01', '6.00', '10');
      }
      if (photo) {
        const channel = MethodChannel('yangyang/reminders');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(
          channel,
          (call) async => call.method == 'journalPhoto'
              ? base64Decode(
                  'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAUklEQVR4nO3PMQ0AAAgDMLQgDv8OhgQuviY10Mr0q568KgEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQGBywK9kHFpfO54dgAAAABJRU5ErkJggg==',
                )
              : null,
        );
        await hit('添加物品照片');
        await see('更换物品照片');
        messenger.setMockMethodCallHandler(channel, null);
      }
      await hit('登记物品');
      await see(location);
    }

    final photos = find.byWidgetPredicate(
      (w) => w is Image && w.semanticLabel == '私人物品缩略图',
    );
    final cold = await repo.diaryOwner() != null;
    await open(cold ? null : 0);
    if (!cold) {
      await add('酸奶', '冷藏下层', '5');
      await add('酸奶', '冷藏上层', '2');
      await hit('冷藏上层');
      await see('2 盒');
      await hit('分批入库');
      await fillBatch('02', '4.20', '12');
      await hit('确认入库');
      await checkBatches();
      link.offline = true;
      await hit('领用 1 盒 · 第1批 · 2026-01-01');
      await hit('冷藏上层');
      await hit('遮挡私人物品缩略图');
      await hit('冷藏上层');
      await hit('取消领用');
      await hit('遮挡私人物品缩略图');
      await hit('领用 1 盒 · 第1批 · 2026-01-01');
      await hit('确认领用');
      await see('第1批 · 2026-01-01 · 剩余 1 盒');
      await hit('丢弃 1 盒 · 第1批 · 2026-01-01');
      await hit('确认丢弃');
      await checkBatches(consumed: true);
      link.offline = false;
      await hit('冷藏上层');
      await hit('冷藏下层');
      await see('未分批 5 盒');
      for (final n in [6, 7, 8]) {
        await hit('分批入库');
        if (n == 8) {
          await fillBatch('04', '4.00', '14');
        } else {
          await fillBatch('03', '3.00', '13');
        }
        await hit('确认入库');
        await see('$n 盒');
      }
      expect(find.text('2026-01-03 购入 1 盒'), findsNWidgets(2));
      await see('2026-01-04 购入 1 盒');
      await see('未分批 5 盒');
      await hit('冷藏下层');
      await add('纸巾', '卧室抽屉', '2');
      await add('咖啡', '厨房', '1');
      await add('纸巾', '玄关柜第二层', '6', photo: true);
      expect(photos, findsOneWidget);
      await hit('玄关柜第二层');
      await see('6 包');
      expect(photos, findsNWidgets(2));
      await hit('遮挡私人物品缩略图');
      await t.pumpAndSettle();
      expect(photos, findsNothing);
      await type(4, '玄关');
      expect(photos, findsNothing);
      debugPrint('ITEM_MASKED_READY');
    } else {
      await see('玄关柜第二层');
      expect(photos, findsNothing);
      await type(4, '上层');
      await hit('冷藏上层');
      await checkBatches(consumed: true);
      await type(4, '纸巾');
      expect(find.text('玄关柜第二层'), findsOneWidget);
      expect(find.text('卧室抽屉'), findsOneWidget);
      expect(find.text('厨房'), findsNothing);
      await type(4, '第二层');
      expect(find.text('卧室抽屉'), findsNothing);
      await hit('玄关柜第二层');
      await see('6 包');
      expect(photos, findsNothing);
      await type(4, '不存在');
      await see('没有匹配的物品');
      await type(4, '玄关');
      await hit('遮挡私人物品缩略图');
      await t.pumpAndSettle();
      expect(photos, findsWidgets);
      await open(1);
      await see('还没有物品');
      await hit('遮挡私人物品缩略图');
      await hit('遮挡私人物品缩略图');
      await type(4, '纸巾');
      expect(find.text('玄关柜第二层'), findsNothing);
      expect(photos, findsNothing);
      await open(0);
      await see('玄关柜第二层');
      expect(photos, findsOneWidget);
      debugPrint('ITEM_COLD_SWITCH_OK');
    }
  });
}

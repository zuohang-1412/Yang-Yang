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

    final base = Platform.isAndroid ? '1390014611' : '1390014620';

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

    Future<void> add(
      String name,
      String location,
      String count, {
      bool photo = false,
    }) async {
      await type(0, name);
      await type(1, location);
      await type(2, count);
      await type(3, '包');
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

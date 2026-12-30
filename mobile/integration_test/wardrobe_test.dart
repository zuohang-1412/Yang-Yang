import 'dart:convert';

import 'package:yangyang/features/diary_store.dart';
import 'package:flutter/services.dart';

import 'dart:ui' as ui;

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
  testWidgets('家庭衣橱', (t) async {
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
        ? '13900342${fixture}1'
        : '13900342${fixture}2';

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

    if (!cold) {
      for (final (i, v) in ['童装', '厅/柜', '2', '件'].indexed) {
        await type('item$i', v);
      }
      await hit('同时登记首批购入信息');
      await type('batch0', date(-10));
      await type('batch1', '3.00');
      await type('batch2', date(15));
      await hit('登记物品');
      await hit('童装');
      await see('暂不估算');
      for (final name in ['红衣', '蓝裤']) {
        if (find.text('位置 厅/柜').evaluate().isEmpty) {
          await hit('单件建档');
        }
        await hit('位置 厅/柜');
        await type('unit-name', name);
        await type('unit-proof', '合成凭证');
        await hit('建档');
        await see('$name · 在家');
      }
    }
    Future<void> pick(bool red) async {
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      canvas.drawColor(
        ui.Color(red ? 0xffff0000 : 0xff0000ff),
        ui.BlendMode.src,
      );
      canvas.drawCircle(
        const ui.Offset(48, 32),
        18,
        ui.Paint()..color = const ui.Color(0xffffffff),
      );
      final picture = recorder.endRecording();
      final image = await picture.toImage(96, 64);
      final png = (await image.toByteData(format: ui.ImageByteFormat.png))!
          .buffer
          .asUint8List();
      image.dispose();
      picture.dispose();
      const channel = MethodChannel('yangyang/reminders');
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async => call.method == 'journalPhoto' ? png : null,
      );
      try {
        await hit('选择穿搭照片');
        await see('移除照片');
      } finally {
        t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        );
      }
    }

    final shown = find.byKey(const ValueKey('outfitPhoto'));
    Future<void> checkPhoto(bool red) async {
      await hit('查看照片');
      final raw = find.descendant(of: shown, matching: find.byType(RawImage));
      for (int i = 0; i < 100; i++) {
        await t.pump(const Duration(milliseconds: 100));
        if (raw.evaluate().isEmpty) continue;
        final image = t.widget<RawImage>(raw).image;
        if (image == null) continue;
        expect(image.width, 96);
        final bytes = await image.toByteData();
        expect(bytes!.getUint8(0), red ? 255 : 0);
        expect(bytes.getUint8(2), red ? 0 : 255);
        return;
      }
      fail('历史照片未解码');
    }

    await hit('家庭衣橱');
    await see('添加衣橱成员');
    if (!cold) {
      await type('closetName', '哥哥');
      await hit('添加衣橱成员');
      await see('哥哥 · 1');
      await type('closetSize', '110');
      await hit('为哥哥 · 1选衣或接收转交');
      await hit('加入衣橱');
      await see('更新分类');
      await hit('加入衣橱');
      await see('红衣 · 110 · 已穿 0 次');
      await hit('冬');
      expect(find.textContaining('已穿 0 次'), findsNothing);
      await hit('春');
      await type('closetSize', '120');
      expect(find.textContaining('已穿 0 次'), findsNothing);
      await type('closetSize', '110');
      await hit('红衣 · 110 · 已穿 0 次');
      await hit('蓝裤 · 110 · 已穿 0 次');
      await pick(true);
      await hit('蓝裤 · 110 · 已穿 0 次');
      expect(find.text('移除照片'), findsNothing);
      await hit('蓝裤 · 110 · 已穿 0 次');
      await pick(true);
      await hit('记录今日穿搭');
      await see('查看照片');
      await type('closetName', '妹妹');
      await hit('添加衣橱成员');
      await see('妹妹 · 2');
      if (find.text('转交给当前成员').evaluate().isEmpty) {
        await hit('为妹妹 · 2选衣或接收转交');
      }
      await hit('转交给当前成员');
      await see('已穿 1 次');
      expect(find.text('查看照片'), findsNothing);
      final garment = t.widget<Text>(find.textContaining('已穿 1 次').first).data!;
      await hit(garment);
      await pick(false);
      await hit('记录今日穿搭');
      await see('已穿 2 次');
    }
    await hit('哥哥 · 1');
    await see('已穿 1 次');
    await checkPhoto(true);
    await hit('妹妹 · 2');
    expect(shown, findsNothing);
    await see('已穿 2 次');
    await checkPhoto(false);
    if (cold) {
      // Replay the original request after cold start and transfer.
      final owner = (await repo.diaryOwner())!;
      Future<bool> verify() async => await repo.diaryOwner() == owner;
      final stored = await wardrobe(owner, verify);
      expect(stored.history, hasLength(2));
      final original = stored.history.last;
      final refs = [
        for (final row in jsonDecode(original['snapshot']) as List)
          garmentRef(row),
      ];
      final photo = await outfitPhoto(
        owner,
        verify,
        original['person'],
        original['id'],
      );
      final replay = await wardrobe(
        owner,
        verify,
        wear: (original['id'], original['person'], refs, photo),
      );
      expect(replay.history, hasLength(2));
      expect(replay.units.map((row) => row['uses']), unorderedEquals([1, 2]));
      await hit('遮挡私人物品缩略图');
      expect(find.text('家庭衣橱'), findsNothing);
      await open(1);
      await hit('家庭衣橱');
      await see('添加衣橱成员');
      expect(find.textContaining('哥哥'), findsNothing);
    }
  });
}

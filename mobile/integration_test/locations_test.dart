import "package:yangyang/features/diary_store.dart";

import 'dart:ui' as ui;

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
  testWidgets('R06 收纳标签与盘点', (t) async {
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
        ? '13900339${fixture}1'
        : '13900339${fixture}2';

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

    const marker = '从照片找回 · 纸巾 · 卧室/架';
    if (!cold) {
      link.offline = true;
      for (final (i, v) in ['纸巾', '厅/柜', '6', '包'].indexed) {
        await type('item$i', v);
      }
      await hit('登记物品');
      await hit('纸巾');
      await hit('从厅/柜移动');
      await type('目标位置（房间/柜/层）', '卧室/架');
      await type('移动数量', '3');
      await type('箱码', 'BX22');
      await type('标签及自定义字段（如 型号：柔软）', '型号：云朵');
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder)
        ..drawColor(const ui.Color(0xffeeeeee), ui.BlendMode.src)
        ..drawRect(
          const ui.Rect.fromLTWH(40, 40, 80, 60),
          ui.Paint()..color = const ui.Color(0xff557799),
        );
      final image = await recorder.endRecording().toImage(240, 160);
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!
          .buffer
          .asUint8List();
      image.dispose();
      const channel = MethodChannel('yangyang/reminders');
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async => call.method == 'journalPhoto' ? bytes : null,
      );
      await hit('添加收纳照片');
      await see('点照片标记物品');
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
      final pin = find.byKey(const ValueKey('pin'));
      await Scrollable.ensureVisible(t.element(pin), alignment: .5);
      await t.pumpAndSettle();
      await t.tapAt(t.getTopLeft(pin) + const Offset(64, 58));
      await t.pumpAndSettle();
      void checkPin() {
        final icon = find.descendant(
          of: pin,
          matching: find.byIcon(Icons.my_location),
        );
        expect(
          (t.getCenter(icon) - t.getTopLeft(pin) - const Offset(64, 58))
              .distance,
          lessThan(1),
        );
      }

      checkPin();
      await t.drag(pin, const Offset(0, -50));
      await t.pumpAndSettle();
      checkPin();
      await hit('确认移动');
      await see('厅/柜 · 3 包');
      await see('卧室/架 · 3 包');
      await hit('从厅/柜移动');
      await type('目标位置（房间/柜/层）', '卧室/架');
      await type('移动数量', '1');
      await hit('确认移动');
      await see('厅/柜 · 2 包');
      await see('卧室/架 · 4 包');
      await hit('盘点卧室/架');
      await hit('取消操作');
      await hit('盘点卧室/架');
      await hit('确认盘点');
      await see('盘点 · 责任人');
      for (final q in ['zj', 'BX22', '云朵', '卧室/架']) {
        await type('item4', q);
        await see(marker);
      }
      await hit('遮挡私人物品缩略图');
      await see('位置已遮挡');
      expect(find.textContaining('卧室'), findsNothing);
      await hit('遮挡私人物品缩略图');
      await see(marker);
      final owner = (await repo.diaryOwner())!;
      Future<bool> ok() async => await repo.diaryOwner() == owner;
      final row = (await localInventory(owner, ok)).items.single;
      Future<void> replay(String id) => placeStock(
        owner,
        ok,
        item: row['id'],
        request: id,
        revision: row['revision'],
        from: '',
        to: '卧室/架',
        quantity: 4,
        labels: '',
      );
      await Future.wait([replay('test'), replay('test')]);
      await expectLater(replay('stale'), throwsStateError);
      expect(
        (await localInventory(owner, ok)).items.single['events'],
        hasLength(4),
      );
      link.offline = false;
      await open(1);
      expect(find.textContaining('卧室'), findsNothing);
      expect(find.text('纸巾'), findsNothing);
      await expectLater(localInventory(owner, ok), throwsStateError);
      await open(0);
    }
    final saved = (await localInventory(
      (await repo.diaryOwner())!,
      () async => await repo.diaryOwner() != null,
    )).items.single['markers'].single;
    expect(saved['x'], closeTo(64 / 220, .01));
    expect(saved['y'], closeTo(58 / (220 * 160 / 240), .01));
    await hit(marker);
    await see('厅/柜 · 2 包');
    await see('卧室/架 · 4 包');
    await see('移动 · 责任人');
    await see('盘点 · 责任人');
    await see('（共 6）');
  });
}

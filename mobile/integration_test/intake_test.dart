import 'dart:ui' as ui;

import 'package:barcode/barcode.dart';
import 'package:yangyang/features/intake_panel.dart';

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
  testWidgets('扫码与批量入库', (t) async {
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

    final base = Platform.isAndroid ? '1390033831' : '1390033832';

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
    if (!cold) {
      link.offline = true;
      await hit('扫码与批量建档');
      final panel = find.byType(IntakePanel);
      final inputs = find.descendant(
        of: panel,
        matching: find.byType(TextField),
      );
      Future<void> fill(List<String> values) async {
        for (final (i, v) in values.indexed) {
          await Scrollable.ensureVisible(
            t.element(inputs.at(i)),
            alignment: .5,
          );
          await t.pumpAndSettle();
          await t.enterText(inputs.at(i), v);
          await t.pumpAndSettle();
        }
      }

      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder)
        ..scale(2)
        ..drawColor(const ui.Color(0xffffffff), ui.BlendMode.src);
      for (final bar
          in Barcode.ean13()
              .make('6901234567892', width: 760, height: 320, drawText: false)
              .whereType<BarcodeBar>()) {
        if (bar.black) {
          canvas.drawRect(
            ui.Rect.fromLTWH(
              100 + bar.left,
              80 + bar.top,
              bar.width,
              bar.height,
            ),
            ui.Paint(),
          );
        }
      }
      final image = await recorder.endRecording().toImage(1920, 960);
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!
          .buffer
          .asUint8List();
      final messenger = t.binding.defaultBinaryMessenger;
      const media = MethodChannel('yangyang/reminders'),
          voice = MethodChannel('yangyang/voice');
      final labelRecorder = ui.PictureRecorder();
      final labelCanvas = ui.Canvas(labelRecorder)
        ..drawColor(const ui.Color(0xffffffff), ui.BlendMode.src);
      final painter = TextPainter(
        text: const TextSpan(
          text: '抽纸两提各六包',
          style: TextStyle(fontSize: 72, color: Color(0xff000000)),
        ),
        textDirection: ui.TextDirection.ltr,
      )..layout();
      painter.paint(labelCanvas, const ui.Offset(50, 50));
      final label = await labelRecorder.endRecording().toImage(700, 220);
      final data = (await label.toByteData(format: ui.ImageByteFormat.png))!
          .buffer
          .asUint8List();
      final recognized = await media.invokeMethod<String>('receiptOCR', data);
      debugPrint(
        "包装识别 $recognized，本机语音可用 ${await voice.invokeMethod<bool>('available')}",
      );
      expect(recognized?.replaceAll(' ', ''), contains('抽纸'));
      var noCode = true;
      IntakePanel.testPhoto = (barcode) async =>
          barcode && !noCode ? bytes : data;
      var denied = true;
      messenger.setMockMethodCallHandler(voice, (c) async {
        if (c.method != 'listen') return null;
        if (denied) throw PlatformException(code: 'denied');
        return '手帕纸两提各六包';
      });
      addTearDown(() {
        IntakePanel.testPhoto = null;
        messenger.setMockMethodCallHandler(voice, null);
      });
      await hit('语音');
      await see('未获权限');
      denied = false;
      await hit('语音');
      await see('手帕纸两提');
      await hit('取消本件');
      await hit('手填');
      await fill(['样品', '小', '柜', '1', '1', '件']);
      await hit('放入暂存篮');
      await hit('样品（小）');
      await fill(['样品', '加大']);
      await hit('放入暂存篮');
      await see('样品（加大）');
      await hit('取消整篮');
      await hit('图片条码');
      await see('未能识别单件物品');
      noCode = false;
      await hit('包装照片');
      await see('本机识别');
      expect(t.widget<TextField>(inputs.at(3)).controller!.text, '2');
      expect(t.widget<TextField>(inputs.at(4)).controller!.text, '6');
      await fill(['抽纸', '薄', '纸柜']);
      await hit('放入暂存篮');
      await hit('图片条码');
      await see('条码 6901234567892');
      await fill(['茶', '小盒', '茶柜', '1', '3', '盒']);
      await hit('放入暂存篮');
      await hit('图片条码');
      await see('已有此码');
      await hit('取消本件');
      expect(find.text('抽纸（薄）'), findsOneWidget);
      await hit('确认入库 2 件');
      await see('已入库');
      await hit('图片条码');
      await see('已有此码');
      expect(t.widget<TextField>(inputs.at(1)).controller!.text, '小盒');
      await hit('取消本件');
      IntakePanel.testPhoto = null;
      link.offline = false;
      await open(1);
      expect(find.text('抽纸（薄）'), findsNothing);
      await open(0);
    }
    await hit('抽纸（薄）');
    await see('12 包');
    await hit('茶（小盒）');
    await see('3 盒');
  });
}

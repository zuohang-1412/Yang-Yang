import 'accounts.dart';

import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:yangyang/features/receipt.dart';
import 'package:http/testing.dart';
import 'package:yangyang/features/chat_service.dart';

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
  testWidgets('票据本机识别', (t) async {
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
            throw StateError('本机票据禁止请求模型');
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

    const again = bool.fromEnvironment('READ_BACK');
    final account = await testAccount(
      repo,
      Platform.isIOS ? '13900149730' : '13900149731',
      '虚构小禾',
    );
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await hit('记一笔 · 本机票据');
    link.offline = true;
    if (again) {
      await see('虚构月亮店 · 38.06 元');
      await t.tap(find.byTooltip('删除本机记录').first);
      await t.pumpAndSettle();
      await hit('确认删除');
      await see('已删除本机记录');
      expect(find.textContaining('虚构月亮店'), findsNothing);
      return;
    }
    final fields = find.byType(TextField);
    String field(int i) => t.widget<TextField>(fields.at(i)).controller!.text;
    if (const bool.fromEnvironment('SYSTEM_PICKER')) {
      await hit('选票据照片识别');
      for (
        var n = 0;
        n < 1200 &&
            (fields.evaluate().isEmpty ||
                find.text('正在本机识别').evaluate().isNotEmpty);
        n++
      ) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(field(0), '月亮商店');
      expect(field(1), '39.07');
      await hit('取消草稿');
      expect(field(0), isEmpty);
      expect(field(1), isEmpty);
      return;
    }
    addTearDown(() => ReceiptEntry.testPhoto = null);
    ReceiptEntry.testPhoto = () async => null;
    await hit('选票据照片识别');
    await see('已取消选图');
    ReceiptEntry.testPhoto = () async => Uint8List(0);
    await hit('选票据照片识别');
    await see('识别失败');
    await t.enterText(fields.first, '手填商户');
    await hit('取消草稿');
    for (final scale in [1, 4]) {
      ReceiptEntry.testPhoto = () => ticket(scale);
      await hit('选票据照片识别');
      for (
        var n = 0;
        n < 300 && find.text('正在本机识别').evaluate().isNotEmpty;
        n++
      ) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.textContaining('识别失败'), findsNothing);
      expect(field(1), '39.07');
      expect(
        field(0).toUpperCase(),
        scale == 4 ? '月亮商店' : anyOf('MOON SHOP', 'M0ON SHOP'),
      );
      expect(
        t
            .widget<FilledButton>(find.widgetWithText(FilledButton, '确认入账'))
            .onPressed,
        isNull,
      );
      if (scale == 1) await hit('取消草稿');
    }
    await t.enterText(fields.first, '虚构月亮店');
    await t.enterText(fields.last, '38.06');
    await hit('已核对商户和实付金额');
    final save = t
        .widget<FilledButton>(find.widgetWithText(FilledButton, '确认入账'))
        .onPressed!;
    save();
    save();
    await see('虚构月亮店 · 38.06 元');
    final rows = await repo.receipts(
      account.profile.yangyangId,
      IdentityRepository.sessionRevision.value,
      IdentityRepository.receiptScope.value,
    );
    expect(rows.where((r) => r['merchant'] == '虚构月亮店'), hasLength(1));
    expect(
      rows.first.keys,
      unorderedEquals(['id', 'date', 'merchant', 'cents']),
    );
    expect(rows.first['cents'], 3806);
    IdentityRepository.receiptScope.value++;
    await t.pump();
    expect(find.textContaining('虚构月亮店'), findsNothing);
  });
}

Future<Uint8List> ticket(int scale) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder)
    ..scale(scale.toDouble())
    ..drawColor(const ui.Color(0xffffffff), ui.BlendMode.src);
  var y = 50.0;
  for (final line in [
    scale == 4 ? '商户：月亮商店' : 'MERCHANT: MOON SHOP',
    'ORDER: 99887766',
    '原价：99.99',
    '优惠：60.92',
    scale == 4 ? '实付金额：39.07' : 'PAID: 39.07',
    '找零：0.93',
  ]) {
    final painter = TextPainter(
      text: TextSpan(
        text: line,
        style: const TextStyle(fontSize: 44, color: ui.Color(0xff000000)),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    painter.paint(canvas, Offset(32, y));
    painter.dispose();
    y += 92;
  }
  final picture = recorder.endRecording();
  final image = await picture.toImage(800 * scale, 680 * scale);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  return bytes!.buffer.asUint8List();
}

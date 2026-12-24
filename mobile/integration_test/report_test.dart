import 'dart:ui' as ui;
import 'dart:typed_data';

import 'package:flutter/services.dart' show MethodChannel;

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
  bool leaked = false;
  bool offline = false;

  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (RegExp(
      '隐私样例|iVBORw0K|2032-02|虚构提醒|2024-04|2024-05|虚构温度计|周期|2024-01|remind|虚构书信小风筝|preparing|pregnant|备孕|孕期|经期|2024-02|2024-03|胎动|宫缩|movement|contraction|2023-12',
    ).hasMatch('$path $body')) {
      leaked = true;
      fail('意外外发个人选择');
    }
    if (offline) throw const ApiFailure('network');

    return super.send(method, path, body: body, token: token);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('检查报告整理', (t) async {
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
    const restore = mode != 'start';
    const reminders = MethodChannel('yangyang/reminders');
    final messenger = t.binding.defaultBinaryMessenger;
    var notifications = 0;
    final png = await ticket(2);
    final native = MethodChannel(
      reminders.name,
      reminders.codec,
      messenger.delegate,
    );

    messenger.setMockMethodCallHandler(reminders, (call) async {
      if (call.method == 'journalPhoto') return png;
      if (call.method == 'receiptOCR') {
        final text = await native.invokeMethod<String>(
          'receiptOCR',
          call.arguments,
        );
        debugPrint('Synthetic OCR $text');
        return text;
      }
      if (call.method.startsWith('show')) notifications++;
      return call.method == 'authorized' ? true : null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(reminders, null);
      expect(notifications, 0);
    });

    addTearDown(() => expect(link.leaked, isFalse));
    const n = int.fromEnvironment('PAIR');
    expect(n, inInclusiveRange(9600, 9618));
    Future<void> login(int id) async {
      await repo.register('1390000$id', 'fictional-test-$id', '虚构小禾');
    }

    if (!restore) await login(n + 1);
    link.offline = restore;
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await see('小家 · 个人工具');
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 2));
    await hit('小家 · 个人工具');

    Future<void> enter(String id, String value) async {
      await t.enterText(find.byKey(ValueKey(id)), value);
      await t.pumpAndSettle();
    }

    if (!restore) await hit('选择孕期');

    await hit('打开检查报告');
    if (!restore) {
      await hit('添加检查报告');
      await hit('选择原报告');
      await see('重新核对并继续填写');
      await hit('重新核对并继续填写');
      await see('已核对第 2 项');
      await enter('prep0', '隐私样例询问');
      await hit('已核对第 1 项');
      await enter('row0-1', '12.345');
      await see('0 个已核对项目');
      await hit('已核对第 1 项');
      await hit('已核对第 2 项');
      await enter('row1-1', '77.55');
      await hit('已核对第 2 项');
      await hit('手动添加项目');
      await enter('row2-0', '未确认');
      await hit('保存资料');
      await see('已保存到本机');
      await see('12.345');
      await see('77.55');
      expect(find.textContaining('未确认'), findsNothing);
      await hit('更正资料');
      await hit('移除第 1 项');
      expect(
        t
            .widget<TextFormField>(find.byKey(const ValueKey('row0-1')))
            .initialValue,
        '77.55',
      );
      expect(
        t.widget<CheckboxListTile>(find.byType(CheckboxListTile).last).value,
        true,
      );
      await enter('row0-1', '88');
      await hit('保存资料');
      await see('请重新核对已有项目');
      await hit('取消填写');
      await see('12.345');
      return;
    }
    await see('12.345');
    await see('77.55');
    await hit('查看原报告');
    await see('隐私样例询问');
    await hit('暂停并关闭入口');
    await see('入口已关闭');
    expect(find.textContaining('隐私样例'), findsNothing);
    Navigator.of(t.element(find.text('入口已关闭'))).pop();
    await t.pumpAndSettle();
    link.offline = false;
    await hit('重新连接');
    await hit('小家 · 个人工具');
    await see('入口已关闭');
    expect(find.text('检查报告整理'), findsNothing);
    await hit('选择孕期');
    await hit('打开检查报告');
    await see('隐私样例询问');
  });
}

Future<Uint8List> ticket(int scale) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder)
    ..scale(scale.toDouble())
    ..drawColor(const ui.Color(0xffffffff), ui.BlendMode.src);
  var y = 50.0;
  for (final line in ['ALPHA 12.34 mg', 'BETA 77.50 mg', 'UNKNOWN']) {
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

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/photo_copies.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('长边缩放后裁剪，原片与三种取景互不覆盖', () async {
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    for (int i = 0; i < 3; i++) {
      canvas.drawRect(
        ui.Rect.fromLTWH(800.0 * i, 0, 800, 600),
        ui.Paint()..color = ui.Color.fromARGB(255, 40 + i * 50, 0, 0),
      );
    }
    final picture = recorder.endRecording();
    final image = await picture.toImage(2400, 600);
    final src = (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer
        .asUint8List();
    image.dispose();
    picture.dispose();
    final before = Uint8List.fromList(src);
    for (final crop in [-1, 0, 1, 2]) {
      final png = await renderCopy(src, [crop, 10, false, false]);
      final codec = await ui.instantiateImageCodec(png);
      final out = (await codec.getNextFrame()).image;
      expect(out.width, crop < 0 ? 1600 : 400);
      expect(out.height, 400);
      final data = await out.toByteData();
      expect(data!.getUint8(200 * 4), 50 + (crop < 0 ? 0 : crop) * 50);
      codec.dispose();
      out.dispose();
      expect(src, before);
    }
  });
  test('调光、黑白、修复不改原片', () {
    final src = Uint8List.fromList([
      10,
      20,
      30,
      255,
      250,
      250,
      250,
      255,
      10,
      20,
      30,
      255,
    ]);
    final out = retouch(src, 3, 20, true, true);
    expect(out[4], 40);
    expect(out[0], 40);
    expect(src[4], 250);
    expect(out[7], 255);
  });
  test('拒绝预览和撤权字段', () {
    final row = <String, dynamic>{'author': 'a', 'photo': 'AQ==', 'id': 'r'};
    expect(candidate(row, 'a', 'h'), true);
    for (final field in [
      'permissions',
      'revoked',
      'viewOnly',
      'preview',
      'exportAllowed',
    ]) {
      expect(candidate({...row, field: true}, 'a', 'h'), false);
    }
    expect(candidate(row, 'b', 'h'), false);
  });
}

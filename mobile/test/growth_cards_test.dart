import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/photo_copies.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('双图拼接与手绘像素，成品无源文件尾部位置数据', () async {
    Future<Uint8List> tile(int color) async {
      final r = ui.PictureRecorder();
      ui.Canvas(r).drawColor(ui.Color(color), ui.BlendMode.src);
      final p = r.endRecording();
      final im = await p.toImage(60, 60);
      final bytes = await im.toByteData(format: ui.ImageByteFormat.png);
      im.dispose();
      p.dispose();
      return Uint8List.fromList([
        ...bytes!.buffer.asUint8List(),
        ...'GPSLocation'.codeUnits,
      ]);
    }

    final png = await paintCard(
      [await tile(0xffff0000), await tile(0xff0000ff)],
      '生日',
      '原话',
      '★',
      '作者',
      false,
      [
        [
          [0.2, 0.5],
          [0.8, 0.5],
        ],
      ],
    );
    expect(String.fromCharCodes(png), isNot(contains('GPSLocation')));
    final codec = await ui.instantiateImageCodec(png);
    final im = (await codec.getNextFrame()).image;
    final bytes = (await im.toByteData())!;
    int pixel(int x, int y) => bytes.getUint32((y * im.width + x) * 4);
    expect(pixel(200, 300), 0xff0000ff);
    expect(pixel(600, 300), 0x0000ffff);
    expect(pixel(200, 400), isNot(pixel(200, 300)));
    im.dispose();
    codec.dispose();
  });
}

import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../api/client.g.dart';

String term(String day) {
  final d = DateTime.parse(day);
  if (d.month == 1) return '${d.year - 1} 秋';
  return '${d.year} ${d.month < 9 ? "春" : "秋"}';
}

Future<Uint8List> portfolio(List<ArtworkItem> selected) async {
  final html = StringBuffer(
    '<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>作品集</title><style>img{max-width:100%}article{white-space:pre-wrap;overflow-wrap:anywhere;break-after:page}</style>',
  );
  const escape = HtmlEscape();
  for (final row in selected) {
    final codec = await ui.instantiateImageCodec(base64Decode(row.original));
    try {
      final frame = await codec.getNextFrame();
      try {
        final png = await frame.image.toByteData(
          format: ui.ImageByteFormat.png,
        );
        html.write(
          '<article><img src="data:image/png;base64,${base64Encode(png!.buffer.asUint8List())}" alt="画作"><p>创作者 ${escape.convert(row.artist)} · 记录人 ${escape.convert(row.recorder)}</p><p>创作日期 ${escape.convert(row.created)}</p>',
        );
        if (row.words.isNotEmpty) {
          html.write('<p>「${escape.convert(row.words)}」</p>');
        }
        html.write('</article>');
        if (html.length > 24000000) throw StateError('请分批导出');
      } finally {
        frame.image.dispose();
      }
    } finally {
      codec.dispose();
    }
  }
  return utf8.encode(html.toString());
}

import 'dart:convert';
import 'dart:typed_data';

import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';

const recordKinds = ['日记', '时光日记', '影像', '健康', '账目', '购物清单', '日程'];
const prompts = {
  '健康': '体温（摄氏度，30–45）',
  '账目': '支出金额（元）',
  '购物清单': '每行一项，最多 30 项',
  '日程': '开始时间 YYYY-MM-DD HH:mm',
};
Future<String> readPhoto(XFile file, {bool journal = false}) async {
  final error = FormatException(
    journal
        ? '请选择不超过 4 MB 的有效 PNG、JPEG 或 GIF 图片'
        : '请选择不超过 4 MB 的有效 PNG 或 JPEG 图片',
  );
  if (await file.length() > 4194304) throw error;
  final bytes = await file.readAsBytes();
  if (bytes.length < 8 ||
      bytes.length > 4194304 ||
      !(journal &&
              const [
                "GIF87a",
                "GIF89a",
              ].contains(String.fromCharCodes(bytes.take(6))) ||
          bytes[0] == 137 && bytes[1] == 80 ||
          bytes[0] == 255 && bytes[1] == 216)) {
    throw error;
  }
  (await decodePhoto(bytes, preview: true)).dispose();
  return base64Encode(bytes);
}

Future<ui.Image> decodePhoto(
  Uint8List bytes, {
  required bool preview,
  bool legacy = false,
}) async {
  if (bytes.isEmpty || bytes.length > 4194304) {
    throw const FormatException('图片大小异常');
  }
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  try {
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    try {
      final w = descriptor.width, h = descriptor.height;
      final limit = legacy && preview ? 16384 : 8192;
      if (w <= 0 || h <= 0 || w > limit || h > limit || w * h > limit * 2048) {
        throw const FormatException('图片尺寸过大，请选择不超过 1677 万像素、单边不超过 8192 的照片');
      }
      final codec = await descriptor.instantiateCodec(
        targetWidth: preview && (w > 320 || h > 320)
            ? (320 * w / (w > h ? w : h)).round().clamp(1, 320)
            : null,
        targetHeight: preview && (w > 320 || h > 320)
            ? (320 * h / (w > h ? w : h)).round().clamp(1, 320)
            : null,
      );
      try {
        return (await codec.getNextFrame()).image;
      } finally {
        codec.dispose();
      }
    } finally {
      descriptor.dispose();
    }
  } finally {
    buffer.dispose();
  }
}

Map<String, dynamic> offlineFields(String kind, String detail, String? photo) {
  final value = detail.trim();
  final result = <String, dynamic>{'kind': kind};
  switch (kind) {
    case '时光日记':
      if (photo != null) {
        result['photo'] = photo;
        result['photoHash'] = sha256.convert(utf8.encode(photo)).toString();
      }
      break;
    case '日记':
      break;
    case '影像':
      if (photo == null) throw const FormatException('请先选择本机图片');
      result['photo'] = photo;
    case '健康':
      if (!RegExp(r'^\d{2}(\.\d)?$').hasMatch(value) ||
          double.parse(value) < 30 ||
          double.parse(value) > 45) {
        throw const FormatException('请输入 30–45 之间的体温，最多一位小数');
      }
      result['temperature'] = double.parse(value);
    case '账目':
      if (!RegExp(r'^\d{1,8}(\.\d{1,2})?$').hasMatch(value) ||
          double.parse(value) <= 0) {
        throw const FormatException('支出须大于零，最多八位整数、两位小数');
      }
      result['cents'] = (double.parse(value) * 100).round();
    case '日程':
      final date = DateTime.tryParse(value);
      if (date == null ||
          date.toIso8601String().substring(0, 16).replaceFirst('T', ' ') !=
              value) {
        throw const FormatException('请填写有效日期和时间，如 2027-01-02 09:30');
      }
      result['starts'] = value;
    case '购物清单':
      final items = value.split('\n').map((s) => s.trim()).toList();
      if (items.length > 30 ||
          items.any((s) => s.isEmpty || s.runes.length > 50) ||
          items.toSet().length != items.length) {
        throw const FormatException('请逐行填写不同商品，最多 30 项，每项 1–50 字');
      }
      result['shopping'] = {for (final item in items) item: false};
    default:
      throw ArgumentError.value(kind);
  }
  return result;
}

String details(Map<String, dynamic> row) => switch (row['kind']) {
  '账目' => '支出 ¥${(row['cents'] / 100).toStringAsFixed(2)}',
  '健康' => '体温 ${row["temperature"]} ℃',
  '日程' => '开始 ${row["starts"]}',
  '购物清单' =>
    (row['shopping'] as Map).entries
        .map((e) => '${e.value ? "已购" : "待购"} ${e.key}')
        .join('\n'),
  _ => '',
};

bool photoOnly(Map<String, dynamic> row) =>
    row['kind'] == '时光日记' &&
    (row['video'] != null ||
        row['photo'] != null ||
        row['photoHash'] != null) &&
    (row['body'] as String).trim().isEmpty;

bool recordAcceptsEmptyBody(
  String kind, {
  required bool appointment,
  required bool media,
}) => appointment || media || const {'健康', '账目', '购物清单'}.contains(kind);

String sharedText(Map<String, dynamic> row) {
  if (photoOnly(row)) throw StateError('local photo');
  if (row['kind'] == null) return row['body'] as String;
  final title = row['kind'] == '日记' && row['date'] != true
      ? (row['title'] as String?)?.trim()
      : null;
  return [
    "${row['date'] == true ? '约会' : row['kind']} · ${row['occurredAt'] ?? row['time']}${title == null || title.isEmpty ? '' : ' · $title'}",
    if (row['date'] == true)
      if (row['place'] case final String place) '地点 $place',
    if (details(row).isNotEmpty) details(row),
    row['body'],
  ].join('\n');
}

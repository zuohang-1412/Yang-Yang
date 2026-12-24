import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';

import 'offline_record.dart';

class PreparationRecord {
  static const labels = [
    '备孕问题',
    '检验项目',
    '数值',
    '单位',
    '资料来源',
    '本人复查日期 YYYY-MM-DD',
    '笔记',
  ];
  final List<String> fields;
  final String image;
  final List<List<String>>? checked;
  PreparationRecord(List<String> values, this.image, {List<List<String>>? rows})
    : checked = rows == null
          ? null
          : List.unmodifiable(rows.map((r) => List<String>.unmodifiable(r))),
      fields = List.unmodifiable(values);

  Future<void> validate() async {
    if (checked != null) {
      if (image.isEmpty ||
          checked!.length > 20 ||
          fields.skip(1).any((e) => e.isNotEmpty)) {
        throw const FormatException();
      }
      for (final row in checked!) {
        if (row.length != 3 ||
            row.any((v) => v.isEmpty || v.trim() != v || v.length > 100) ||
            !RegExp(r'^[+-]?[0-9]+(?:\.[0-9]+)?$').hasMatch(row[1]) ||
            double.tryParse(row[1])?.isFinite != true) {
          throw const FormatException('请核对项目、数字和单位');
        }
      }
    }
    if (fields.length != labels.length ||
        fields.any((s) => s.length > 500 || s.trim() != s)) {
      throw const FormatException();
    }
    final [question, item, value, unit, source, date, note] = fields;
    if ([question, item, date, note, image].every((s) => s.isEmpty)) {
      throw const FormatException('请填写资料或选择报告');
    }
    if ([item, value, unit].any((s) => s.isNotEmpty) &&
        (item.isEmpty ||
            unit.isEmpty ||
            !RegExp(r'^[+-]?[0-9]+(?:\.[0-9]+)?$').hasMatch(value) ||
            double.tryParse(value)?.isFinite != true)) {
      throw const FormatException('请核对检验项目、数字和单位');
    }
    if ((item.isNotEmpty || image.isNotEmpty) &&
        checked == null &&
        source.isEmpty) {
      throw const FormatException('请填写检验或报告来源');
    }
    if (date.isNotEmpty &&
        (!RegExp(r'^[1-9]\d{3}-\d\d-\d\d$').hasMatch(date) ||
            DateTime.tryParse('${date}T00:00Z')
                    ?.toIso8601String()
                    .split('T')
                    .first !=
                date)) {
      throw const FormatException('请核对复查日期');
    }
    if (image.isNotEmpty) {
      if (image.length > 5592408 ||
          await readPhoto(XFile.fromData(base64Decode(image))) != image) {
        throw const FormatException();
      }
    }
  }

  Map<String, dynamic> toJson() => {
    'fields': fields,
    'image': image,
    if (checked != null) 'checked': checked,
  };
}

typedef PreparationFolder = ({String version, List<PreparationRecord> records});
String encodeFolder(PreparationFolder folder) {
  final body = jsonEncode([folder.version, folder.records]);
  if (body.length > 11500000 || folder.records.length > 100) {
    throw const FormatException('资料夹空间不足');
  }
  return '${sha256.convert(utf8.encode(body))}:$body';
}

Future<PreparationFolder> decodeFolder(String? raw) async {
  if (raw == null) return (version: '', records: const <PreparationRecord>[]);
  if (raw.length > 11500065) throw const FormatException();
  final [String version, List entries] = jsonDecode(raw.substring(65)) as List;
  final folder = (
    version: version,
    records: List<PreparationRecord>.unmodifiable(
      entries.map(
        (e) => PreparationRecord(
          List<String>.from(e['fields']),
          e['image'],
          rows: (e['checked'] as List?)
              ?.map((r) => List<String>.from(r))
              .toList(),
        ),
      ),
    ),
  );
  if (version.isEmpty || encodeFolder(folder) != raw) {
    throw const FormatException();
  }
  for (final entry in folder.records) {
    await entry.validate();
  }
  return folder;
}

// Only suggest complete single lines. Never join columns across rows.
List<List<String>> reportCandidates(String text) {
  final line = RegExp(
    r'^([A-Za-z一-龥][A-Za-z一-龥0-9 ()_-]{0,59}?)\s+([+-]?\d{1,16}(?:\.\d{1,12})?)\s*([a-zA-Zμµ%‰一-龥][a-zA-Zμµ%‰一-龥0-9/^.·-]{0,29})$',
  );
  return [
    for (final raw in text.split('\n').take(500))
      if (raw.length <= 160)
        if (line.firstMatch(raw.trim()) case final RegExpMatch match)
          [match[1]!.trim(), match[2]!, match[3]!],
  ].take(20).toList();
}

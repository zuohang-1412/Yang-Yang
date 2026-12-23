import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

String _digest(Object? value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

// Typed values keep Dart and Python independent of map order and float printing.
Object? _value(Object? value) {
  if (value is double) {
    final raw = ByteData(8)..setFloat64(0, value);
    return [
      'double',
      raw.buffer
          .asUint8List()
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join(),
    ];
  }
  if (value is Map) {
    final pairs = [
      for (final entry in value.entries)
        [_digest(entry.key), _value(entry.value)],
    ];
    pairs.sort((a, b) => (a.first as String).compareTo(b.first as String));
    return ['object', pairs];
  }
  if (value is List) return ['array', value.map(_value).toList()];
  if (value is String) {
    return ['text', sha256.convert(utf8.encode(value)).toString()];
  }
  return value;
}

/// Built from selected source rows, before the transfer projection. Never sent
/// to the storage service. The video reader checks the original hash and length
/// while streaming, before the first encrypted block is uploaded.
class SourceManifest {
  final List<String> _records = [];
  final Set<String> _ids = {};
  int _photos = 0, _videos = 0;
  String get counts => '${_records.length} 条记录 · $_photos 张照片 · $_videos 段视频';
  void _add(Map<String, dynamic> fields) {
    final id = fields['id'];
    if (id is! String ||
        id.isEmpty ||
        !_ids.add(id) ||
        fields['body'] is! String) {
      throw const FormatException();
    }
    _records.add(_digest(_value(fields)));
  }

  void family(String id, String body, int version) =>
      _add({'id': id, 'body': body, 'version': version});
  void personal(Map<String, dynamic> row) {
    final fields = {
      for (final name in [
        'id',
        'kind',
        'version',
        'body',
        'time',
        'occurredAt',
        'subject',
        'date',
        'shopping',
        'temperature',
        'cents',
        'starts',
      ])
        if (row.containsKey(name)) name: row[name],
    };
    if (row['photo'] != null ||
        row['photoHash'] != null ||
        row['kind'] == '影像') {
      final data = row['photo'];
      if (data is! String) throw const FormatException();
      final raw = base64Decode(data);
      fields['photo'] = [raw.length, sha256.convert(raw).toString()];
      _photos++;
    }
    if (row['video'] != null || row['videoBytes'] != null) {
      if (row['video'] is! String || row['videoBytes'] is! int) {
        throw const FormatException();
      }
      fields['clip'] = [row['videoBytes'], row['video']];
      _videos++;
    }
    _add(fields);
  }

  String code(String archive, String owner, String scope) {
    if (_records.isEmpty) throw const FormatException();
    final sorted = [..._records]..sort();
    final bytes = sha256
        .convert(
          utf8.encode(jsonEncode(['YY1', archive, owner, scope, sorted])),
        )
        .bytes;
    return 'YY1-${base64Url.encode(bytes).replaceAll('=', '')}';
  }
}

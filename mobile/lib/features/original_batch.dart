import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';

class MediaNote {
  MediaNote({
    required this.day,
    this.person = '',
    this.topic = '',
    this.captured = '',
    this.caption = '',
    this.pair = '',
  });
  final String day;
  String person, topic, captured, caption, pair;
  bool get valid {
    if (captured.isEmpty) return true;
    if (!RegExp(
      r'^\d{4}-\d\d-\d\dT(?:[01]\d|2[0-3]):[0-5]\d:[0-5]\d(?:\.\d{1,6})?(?:Z|[+-](?:(?:0\d|1[0-3]):[0-5]\d|14:00))$',
    ).hasMatch(captured)) {
      return false;
    }
    final date = captured.substring(0, 10);
    return DateTime.tryParse('${date}T00:00:00Z')
                ?.toIso8601String()
                .substring(0, 10) ==
            date &&
        !date.startsWith('0000');
  }

  String get source => captured.isEmpty ? '日记日期' : '本人填写拍摄时间';
  String get time => captured.isEmpty ? day : captured;
  bool matches(String month, String who, String theme) =>
      (month.isEmpty || (valid && time.startsWith(month))) &&
      (who.isEmpty || person == who) &&
      (theme.isEmpty || topic == theme);
}

Uint8List packOriginals(
  Map<String, MediaNote> selected,
  Map<String, Uint8List> files,
) {
  if (selected.isEmpty) throw const FormatException();
  final zip = Archive();
  final records = <Map<String, Object>>[];
  final groups = <String, List<String>>{};
  for (final entry in selected.entries) {
    final n = entry.value;
    final data = files[entry.key];
    if (!n.valid || data == null || data.isEmpty) throw const FormatException();
    final photo = entry.key.endsWith('/photo');
    final kind = photo ? 'photo' : 'video';
    if (n.pair.isNotEmpty) (groups[n.pair] ??= []).add(kind);
    final ext = photo
        ? (data.first == 137 ? 'png' : 'jpg')
        : (data.length >= 12 &&
                  ascii.decode(data.sublist(8, 12), allowInvalid: true) ==
                      'qt  '
              ? 'mov'
              : 'mp4');
    final name =
        'media-${(records.length + 1).toString().padLeft(4, '0')}.$ext';
    zip.addFile(ArchiveFile.bytes(name, data));
    records.add({
      'file': name,
      'kind': kind,
      'bytes': data.length,
      'sha256': sha256.convert(data).toString(),
      'caption': n.caption,
      'livePair': n.pair.isEmpty ? 0 : groups.keys.toList().indexOf(n.pair) + 1,
      'capturedAt': n.captured,
      'diaryDay': n.day,
      'timeSource': n.source,
    });
  }
  for (final g in groups.values) {
    if (g.length != 2 || g.toSet().length != 2) {
      throw const FormatException('实况需一张照片和一段视频');
    }
  }
  zip.addFile(
    ArchiveFile.bytes(
      'manifest.json',
      utf8.encode(
        const JsonEncoder.withIndent('  ').convert({
          'exportedAt': DateTime.now().toUtc().toIso8601String(),
          'files': records,
        }),
      ),
    ),
  );
  return Uint8List.fromList(ZipEncoder().encode(zip));
}

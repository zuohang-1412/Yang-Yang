import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';

const storyLimit = 32 * 1024 * 1024;

class PortableStory {
  PortableStory(
    this.kind,
    this.author,
    this.date,
    this.source,
    this.title,
    this.ext,
    this.bytes,
  );
  final String kind, author, date, source, title, ext;
  final List<int> bytes;
  Map<String, dynamic> metadata(int n) => {
    'path': '$n.$ext',
    'kind': kind,
    'title': title,
    'author': author,
    'date': date,
    'source': source,
    'size': bytes.length,
    'sha256': sha256.convert(bytes).toString(),
  };
}

Map<String, List<int>> storyFiles(List<PortableStory> items) {
  if (items.isEmpty || items.length > 200) throw const FormatException();
  final files = <String, List<int>>{};
  final rows = <Map<String, dynamic>>[];
  int size = 0;
  for (final item in items) {
    size += item.bytes.length;
    if (size > storyLimit) throw RangeError('size');
    if (item.bytes.isEmpty ||
        DateTime.tryParse(item.date) == null ||
        [item.source, item.author, item.kind].any((v) => v.trim().isEmpty)) {
      throw const FormatException();
    }
    final row = item.metadata(rows.length + 1);
    rows.add(row);
    files[row['path']] = item.bytes;
  }
  final index = utf8.encode(
    const JsonEncoder.withIndent('  ').convert({
      'version': 1,
      'instructions': '在登录页选择「离线试读故事包」，打开原 ZIP。也可解压后按 path 阅读 UTF-8 文字、图片及音视频。按 size（字节）和 sha256 核对原件，用 manifest.sha256 核对本清单。校验不证明来源。请保管好未加密副本。',
      'count': items.length,
      'items': rows,
    }),
  );
  if (index.length > 1024 * 1024) throw RangeError('index');
  return {
    ...files,
    'manifest.json': index,
    'manifest.sha256': ascii.encode(sha256.convert(index).toString()),
  };
}

Uint8List packStory(Map<String, List<int>> files) {
  final zip = Archive();
  for (final e in files.entries) {
    zip.addFile(
      ArchiveFile.bytes(e.key, e.value)..compression = CompressionType.none,
    );
  }
  return ZipEncoder().encodeBytes(zip, level: 0);
}

class StoryFileIssues extends FormatException {
  StoryFileIssues(List<String> issues)
    : details = List.unmodifiable(issues),
      super('原件核对未通过');
  final List<String> details;
}

List<PortableStory> readStory(Uint8List bytes) {
  if (bytes.length > storyLimit + 2097152) throw const FormatException();
  // Our writer emits a single stored ZIP with no comment or ZIP64.
  // Bound the central directory and local methods before any decoder runs.
  final dataView = ByteData.sublistView(bytes);
  int short(int at) => dataView.getUint16(at, Endian.little);
  int word(int at) => dataView.getUint32(at, Endian.little);
  final end = bytes.length - 22;
  if (end < 0 || word(end) != 0x06054b50 || short(end + 20) != 0) {
    throw const FormatException();
  }
  final count = short(end + 10);
  var cursor = word(end + 16);
  if (count < 2 || count > 202 || cursor + word(end + 12) != end) {
    throw const FormatException();
  }
  int declared = 0;
  for (int i = 0; i < count; i++) {
    final local = word(cursor + 42);
    declared += word(cursor + 24);
    if (word(cursor) != 0x02014b50 ||
        word(local) != 0x04034b50 ||
        short(cursor + 10) != 0 ||
        short(local + 8) != 0 ||
        short(cursor + 30) != 9 ||
        word(cursor + 46 + short(cursor + 28)) != 0x00055455 ||
        short(local + 28) != 0 ||
        word(cursor + 20) != word(cursor + 24) ||
        declared > bytes.length) {
      throw const FormatException();
    }
    cursor += 55 + short(cursor + 28) + short(cursor + 32);
  }
  if (cursor != end) throw const FormatException();
  final zip = ZipDecoder().decodeBytes(bytes, verify: true);
  if (zip.files.length != count) throw const FormatException();
  final files = <String, List<int>>{};
  int total = 0;
  for (final f in zip.files) {
    total += f.size;
    if (!f.isFile ||
        f.size <= 0 ||
        total > storyLimit + 1048576 + 64 ||
        files.containsKey(f.name) ||
        files.length >= 202) {
      throw const FormatException();
    }
    files[f.name] = f.content;
  }
  final index = files.remove('manifest.json')!;
  if (index.length > 1048576 ||
      ascii.decode(files.remove('manifest.sha256')!) !=
          sha256.convert(index).toString()) {
    throw const FormatException();
  }
  final data = jsonDecode(utf8.decode(index));
  final rows = data['items'] as List;
  if (data['version'] != 1 ||
      rows.isEmpty ||
      rows.length != data['count'] ||
      rows.length > 200) {
    throw const FormatException();
  }
  final result = <PortableStory>[];
  final issues = <String>[];
  for (final (i, r) in rows.indexed) {
    final path = r['path'] as String;

    final ext = path.split('.').last;
    if (!{'txt', 'png', 'jpg', 'wav', 'mp4', 'mov', 'm4a'}.contains(ext) ||
        path != '${i + 1}.$ext') {
      throw const FormatException();
    }
    final raw = files.remove(path);
    if (raw == null) {
      issues.add('缺少 $path');
      continue;
    }
    if (r['size'] != raw.length ||
        r['sha256'] != sha256.convert(raw).toString()) {
      issues.add('损坏 $path');
      continue;
    }
    if (ext == 'txt') utf8.decode(raw);
    result.add(
      PortableStory(
        r['kind'],
        r['author'],
        r['date'],
        r['source'],
        r['title'],
        ext,
        raw,
      ),
    );
  }
  if (files.isNotEmpty) throw const FormatException();
  if (issues.isNotEmpty) throw StoryFileIssues(issues);
  storyFiles(result);
  return result;
}

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/widgets.dart' as pw;

import 'package:share_plus/share_plus.dart';
import 'package:uuid/uuid.dart';

import 'diary_store.dart';
import 'offline_record.dart' show decodePhoto;

String checksum(List<int> data) => sha256.convert(data).toString();

// Rasterize with the platform fonts so offline Chinese text needs no font download.
Future<Uint8List> memoir(
  List<String> pages,
  Uint8List? cover,
  Map<int, Uint8List> pictures,
) async {
  var pageCount = 0;
  final doc = pw.Document();
  Future<void> addPhoto(Uint8List original) async {
    final image = await decodePhoto(original, preview: true, legacy: true);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    final photo = pw.MemoryImage(bytes!.buffer.asUint8List());
    doc.addPage(
      pw.Page(
        build: (_) => pw.Center(child: pw.Image(photo, fit: pw.BoxFit.contain)),
      ),
    );
  }

  if (cover != null) await addPhoto(cover);
  for (final (index, text) in pages.indexed) {
    if (pictures.containsKey(index)) await addPhoto(pictures[index]!);
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: const TextStyle(fontSize: 30, color: Color(0xff202020)),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: 960);
    try {
      final lines = painter.computeLineMetrics();
      for (int i = 0; i < lines.length; i += 26) {
        if (++pageCount > 100) throw RangeError("pages");
        final top = lines[i].baseline - lines[i].ascent;
        final bottom = lines[(i + 25).clamp(0, lines.length - 1)];
        final height = (bottom.baseline + bottom.descent - top).ceil() + 2;
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder)
          ..drawColor(const Color(0xffffffff), BlendMode.src);
        painter.paint(canvas, Offset(0, -top));
        final picture = recorder.endRecording();
        final image = await picture.toImage(960, height);
        picture.dispose();
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        image.dispose();
        final page = pw.MemoryImage(bytes!.buffer.asUint8List());
        doc.addPage(
          pw.Page(build: (_) => pw.Image(page, fit: pw.BoxFit.contain)),
        );
      }
    } finally {
      painter.dispose();
    }
  }
  return doc.save();
}

Future<Uint8List> packageBytes(
  String format,
  List<ArchiveEntry> entries,
  Map<String, Uint8List> media,
  String? cover,
) async {
  if (entries.length > 500 ||
      entries.fold<int>(0, (n, e) => n + e.body.length) > 500000) {
    throw RangeError('size');
  }
  final files = <String, Uint8List>{};
  final records = <Map<String, Object?>>[];
  final pages = <String>[];
  for (final e in entries) {
    final number = records.length + 1;
    final data = media[e.id];
    String? name;
    if (!e.missing &&
        (e.kind == ArchiveKind.photo || e.kind == ArchiveKind.video)) {
      if (data == null) throw const FormatException();
      name =
          '$number.${e.kind == ArchiveKind.video
              ? 'mp4'
              : data.first == 137
              ? 'png'
              : 'jpg'}';
      files[name] = data;
    }
    final text =
        '${e.label}\n作者 ${e.author}\n原日期 ${e.date.isEmpty ? '未知' : e.date}${e.accepted.isEmpty ? '' : '\n接收时间 ${e.accepted}'}\n${e.missing ? '缺件' : name ?? e.body}';
    pages.add(text);
    if (format == 'diary' && !e.missing) {
      name = '$number.txt';
      files[name] = utf8.encode(text);
    }
    records.add({
      'kind': e.kind.name,
      'title': e.label,
      'author': e.author,
      'originalDate': e.date.isEmpty ? null : e.date,
      'accepted': e.accepted,
      'body': e.missing ? '' : e.body,
      'missing': e.missing,
      'file': name,
      'cover': e.id == cover,
    });
  }
  if (format == 'pdf') {
    files['memoir.pdf'] = await memoir(
      ['人生回忆录', ...pages],
      cover == null ? null : media[cover]!,
      {
        for (final (i, e) in entries.indexed)
          if (e.kind == ArchiveKind.photo && !e.missing && e.id != cover)
            i + 1: media[e.id]!,
      },
    );
  }
  files['records.json'] = utf8.encode(jsonEncode(records));
  files['manifest.json'] = utf8.encode(
    jsonEncode({
      'format': format,
      'sha256': {for (final f in files.entries) f.key: checksum(f.value)},
    }),
  );
  final archive = Archive();
  for (final f in files.entries) {
    archive.addFile(ArchiveFile.bytes(f.key, f.value));
  }
  return ZipEncoder().encodeBytes(archive, level: 0);
}

List<dynamic> readPackage(Uint8List bytes) {
  final archive = ZipDecoder().decodeBytes(bytes, verify: true);
  final files = {for (final file in archive.files) file.name: file.content};
  final manifest = jsonDecode(utf8.decode(files.remove('manifest.json')!));
  final hashes = manifest['sha256'] as Map;
  if (files.length + 1 != archive.length ||
      hashes.length != files.length ||
      files.entries.any((e) => checksum(e.value) != hashes[e.key])) {
    throw const FormatException();
  }
  final records = jsonDecode(utf8.decode(files['records.json']!)) as List;
  for (final r in records) {
    if (r['author'].toString().trim().isEmpty ||
        !r.containsKey('originalDate') ||
        (r['file'] != null && !files.containsKey(r['file']))) {
      throw const FormatException();
    }
  }
  return records;
}

// Run once per UI isolate, before the first export can create its directory.
final archiveRecovery = getTemporaryDirectory().then(recoverArchives);
Future<void> recoverArchives(Directory root) async {
  await for (final dir in root.list(followLinks: false)) {
    if (dir is! Directory ||
        !dir.path.split('/').last.startsWith('yy-export-')) {
      continue;
    }
    await for (final item in dir.list(followLinks: false)) {
      if (item is! File || !item.path.endsWith('.zip')) continue;
      final target = File(
        '${root.path}/share_plus/${item.uri.pathSegments.last}',
      );
      if (await target.exists() &&
          await target.length() != await item.length()) {
        await target.delete();
      }
    }
    await dir.delete(recursive: true);
  }
}

Future<void> publishPackage(
  Uint8List bytes,
  Future<bool> Function() allowed,
  Future<void> Function(File) deliver, {
  Directory? root,
  List<ArchiveEntry>? sources,
}) async {
  final dir = await (root ?? await getTemporaryDirectory()).createTemp(
    'yy-export-',
  );
  try {
    final tmp = await File('${dir.path}/partial')
        .writeAsBytes(bytes, flush: true);
    final copy = await tmp.readAsBytes();
    if (checksum(copy) != checksum(bytes)) throw const FormatException();
    final records = readPackage(copy);
    if (sources != null) {
      if (records.length != sources.length) throw const FormatException();
      for (final (index, e) in sources.indexed) {
        final r = records[index];
        if (r['author'] != e.author ||
            r['originalDate'] != (e.date.isEmpty ? null : e.date) ||
            r['accepted'] != e.accepted ||
            r['missing'] != e.missing ||
            r['title'] != e.label ||
            r['body'] != (e.missing ? '' : e.body) ||
            r['kind'] != e.kind.name) {
          throw const FormatException();
        }
      }
    }
    final file = await tmp.rename(
      '${dir.path}/archive-${const Uuid().v4()}.zip',
    );
    if (!await allowed()) throw StateError('changed');
    await deliver(file);
  } finally {
    await dir.delete(recursive: true);
  }
}

Future<void> shareArchive(
  File file,
  Future<ShareResult> Function() send, {
  Directory? cache,
}) async {
  final name = file.uri.pathSegments.last;
  var cleanup = true;
  try {
    final result = await send();
    cleanup = result.status == ShareResultStatus.dismissed;
    if (cleanup) throw StateError('dismissed');
  } finally {
    if (cleanup && (Platform.isAndroid || cache != null)) {
      final copy = File(
        '${(cache ?? await getTemporaryDirectory()).path}/share_plus/$name',
      );
      if (await copy.exists()) await copy.delete();
    }
  }
}

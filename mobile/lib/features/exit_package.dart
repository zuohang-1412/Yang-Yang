import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart';

import 'offline_record.dart' show decodePhoto;

const exitHelp =
    '缺件或损坏请回原设备找原件、重新迁出，或向迁出专席 exit@yangyang.example 报文件编号（模拟，不发送私人内容）。';
const exitLimit = 80 * 1024 * 1024;
String exitHash(List<int> bytes) => sha256.convert(bytes).toString();

class ExitPackage {
  ExitPackage(this.section, this.owner, {this.selected, this.scan = false});
  final Set<String>? selected;
  final bool scan;
  bool includes(String id) => selected?.contains(id) ?? true;
  final String section, owner;
  final files = <String, List<int>>{};
  final rows = <Map<String, dynamic>>[];
  int total = 0;

  void add(String id, String kind, List<int>? bytes, {String format = 'json'}) {
    if (!includes(id)) return;
    if (scan) {
      rows.add({'id': id, 'kind': kind});
      return;
    }
    total += bytes?.length ?? 0;
    if (total > exitLimit) throw RangeError('size');
    final path = 'records/${rows.length + 1}.$format';
    rows.add({
      'id': id,
      'kind': kind,
      'path': path,
      'size': bytes?.length,
      'hash': bytes == null ? null : exitHash(bytes),
    });
    if (bytes != null) files[path] = bytes;
  }

  List<int> get manifest => utf8.encode(
    jsonEncode({
      'version': 1,
      'owner': owner,
      'section': section,
      'records': rows,
    }),
  );
  Uint8List encode() {
    final zip = Archive();
    final index = manifest;
    for (final e in {
      ...files,
      'manifest.json': index,
      'manifest.sha256': ascii.encode(exitHash(index)),
    }.entries) {
      zip.addFile(ArchiveFile.bytes(e.key, e.value));
    }
    return ZipEncoder().encodeBytes(zip, level: 0);
  }
}

typedef ExitReport = ({
  int readable,
  int references,
  List<String> issues,
  List<String> details,
});
String describeExit(ExitReport r) =>
    '独立可读 ${r.readable} 份 · 需在线授权的家庭引用 ${r.references} 条 · 缺件或损坏 ${r.issues.length} 份\n${[...r.issues, ...r.details].join("\n")}\n$exitHelp';

// No repository, account, preview cache or source database on the receiving side.
Future<ExitReport> inspectExit(Uint8List bytes) async {
  if (bytes.length > exitLimit + 1024 * 1024) throw const FormatException();
  final archive = ZipDecoder().decodeBytes(bytes);
  final files = <String, ArchiveFile>{};
  var size = 0;
  for (final file in archive.files) {
    size += file.size;
    if (!file.isFile ||
        file.size < 0 ||
        size > exitLimit + 1024 * 1024 ||
        files.containsKey(file.name)) {
      throw const FormatException();
    }
    files[file.name] = file;
  }
  final index = files.remove('manifest.json')!.content;
  if (ascii.decode(files.remove('manifest.sha256')!.content) !=
      exitHash(index)) {
    throw const FormatException();
  }
  final plan = jsonDecode(utf8.decode(index));
  final personal = plan['section'] == 'personal';
  if (plan['version'] != 1 ||
      (plan['records'] as List).isEmpty ||
      (!personal && plan['section'] != 'family') ||
      !RegExp(r'^YY[0-9]{10}$').hasMatch(plan['owner'])) {
    throw const FormatException();
  }
  final ids = <String>{};
  var readable = 0, refs = 0;
  final issues = <String>[], details = <String>[];
  for (final (i, row) in (plan['records'] as List).indexed) {
    final path = row['path'] as String, kind = row['kind'] as String;
    final format = path.split('.').last;
    if (path != 'records/${i + 1}.$format' ||
        !ids.add(row['id']) ||
        !(personal
                ? const {
                    '成长礼',
                    '本人日程',
                    '本人账目',
                    '个人资料',
                    '本机资料',
                    '纪念日',
                    '待办',
                    '日记',
                    '照片',
                    '视频',
                    '云样本',
                    '隔离样本',
                    '物品',
                  }
                : const {'本人家庭素材', '获准导出', '本人分享引用'})
            .contains(kind)) {
      throw const FormatException();
    }
    final file = files.remove(path);
    final label = '#${i + 1} $kind · ${row["id"]}';
    if (file == null) {
      issues.add('$label 缺件');
      continue;
    }
    try {
      final data = file.content;
      if (data.isEmpty ||
          data.length != row['size'] ||
          exitHash(data) != row['hash']) {
        throw const FormatException();
      }
      switch (kind) {
        case '照片':
          (await decodePhoto(data, preview: true, legacy: true)).dispose();
        case '视频':
          if (data.length < 12 || ascii.decode(data.sublist(4, 8)) != 'ftyp') {
            throw const FormatException();
          }
          await probeArchiveVideo(data);
        case '云样本':
        case '隔离样本':
          utf8.decode(data);
        default:
          final value = jsonDecode(utf8.decode(data));
          if (value is! Map || value.isEmpty) throw const FormatException();
          if (kind == '本人分享引用') {
            if (value['family'] is! String ||
                value['record'] is! String ||
                value['version'] is! int) {
              throw const FormatException();
            }
            refs++;
            details.add('$label 仅引用');
            continue;
          }
      }
      readable++;
      details.add('$label 可读');
    } catch (_) {
      issues.add('$label 损坏');
    }
  }
  if (files.isNotEmpty) throw const FormatException();
  return (
    readable: readable,
    references: refs,
    issues: issues,
    details: details,
  );
}

Future<void> probeArchiveVideo(Uint8List bytes) async {
  final temp = await (await getTemporaryDirectory()).createTemp('yy-export-');
  try {
    final file = await File('${temp.path}/clip.mp4')
        .writeAsBytes(bytes, flush: true);
    final player = VideoPlayerController.file(file);
    try {
      await player.initialize().timeout(const Duration(seconds: 15));
      if (player.value.size.isEmpty || player.value.duration <= Duration.zero) {
        throw const FormatException();
      }
      await player.setVolume(0);
      await player.play();
      for (var i = 0; i < 50; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        if (player.value.hasError) break;
        if (player.value.position > Duration.zero || player.value.isCompleted) {
          return;
        }
      }
      throw const FormatException();
    } finally {
      await player.dispose();
    }
  } finally {
    await temp.delete(recursive: true);
  }
}

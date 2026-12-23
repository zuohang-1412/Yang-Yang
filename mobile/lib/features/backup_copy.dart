import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:uuid/uuid.dart';

import '../api/client.g.dart';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';

String recoveryCode() {
  final random = Random.secure();
  return base64Url.encode(List.generate(32, (_) => random.nextInt(256)));
}

final _cipher = AesGcm.with256bits();
Future<List<int>> sealCopy(List<int> bytes, String code) async =>
    (await _cipher.encrypt(
      bytes,
      secretKey: SecretKey(base64Url.decode(code)),
    )).concatenation();

Future<List<int>> openCopy(List<int> bytes, String code) => _cipher.decrypt(
  SecretBox.fromConcatenation(bytes, nonceLength: 12, macLength: 16),
  secretKey: SecretKey(base64Url.decode(code)),
);

typedef SendBlock = Future<CopyReceipt> Function(CopyRequest);
CopyRequest _request(
  BackupInfo info,
  String owner,
  String action,
  int part, [
  String data = '',
]) => CopyRequest(
  archive: info.archive,
  scope: info.scope,
  total: info.total,
  digest: info.digest,
  owner: owner,
  action: action,
  part: part,
  data: data,
);

Future<Digest> verifyArchive(
  BackupInfo info,
  String owner,
  String code,
  SendBlock send, {
  void Function(List<int>)? inspect,
}) async {
  final output = _Result();
  final hash = sha256.startChunkedConversion(output);
  Stream<List<int>> blocks() async* {
    for (int i = 0; i < info.total; i++) {
      final res = await send(_request(info, owner, 'get', i));
      if (!res.ready) throw const FormatException();
      final bytes = base64Decode(res.data);
      hash.add(bytes);
      final clear = info.scope == '个人' ? await openCopy(bytes, code) : bytes;
      inspect?.call(clear);
      yield clear;
    }
  }

  final restored = await sha256.bind(blocks()).single;
  hash.close();
  if (output.value.toString() != info.digest) throw const FormatException();
  return restored;
}

class _Result implements Sink<Digest> {
  late Digest value;
  @override
  void add(Digest data) {
    value = data;
  }

  @override
  void close() {}
}

class MissingOriginals implements Exception {
  const MissingOriginals(this.reasons);
  final List<String> reasons;
}

const _wireSize = 256 * 1024;
int _plainSize(String scope) => scope == '个人' ? _wireSize - 28 : _wireSize;
int _maxParts(String scope) => scope == '个人' ? 320 : 8;

class ArchiveTooLarge implements Exception {
  final String scope;
  final int bytes;
  const ArchiveTooLarge(this.scope, this.bytes);
  String get message => capacityHint(scope, bytes);
}

String capacityHint(String scope, [int? bytes]) {
  final personal = scope == '个人';
  final limit = _maxParts(scope) * _plainSize(scope);
  final selected = bytes == null ? '' : '已选内容至少 $bytes 字节，';
  return '${personal ? "个人" : "家庭"}副本超限 · $selected上限 $limit 字节（${_maxParts(scope)} 块，含清单与编码）。${personal ? "请减少勾选的记录或视频，分批创建。" : "当前家庭清单需要完整保存，暂不支持拆分。请保留本机内容，勿删除记录或撤回分享。"}原件和已有副本保留。';
}

int archiveParts(String scope, int length) {
  if (length <= 0) throw const FormatException();
  final size = _plainSize(scope);
  final count = (length + size - 1) ~/ size;
  if (count > _maxParts(scope)) throw ArchiveTooLarge(scope, length);
  return count;
}

typedef EmitBytes = Future<void> Function(List<int>);
typedef WriteClip = Future<void> Function(Map<String, dynamic>, EmitBytes);

// Keep JSON framing identical to the recovery client. Only metadata and photo
// references are retained here. A video is opened only after the whole plan fits.
class BackupPlan {
  final List<Future<void> Function(EmitBytes)> _writers = [];
  int _length = 0;
  int get length => _length;
  late final Digest stamp;
  Future<void> write(EmitBytes emit) async {
    for (final writer in _writers) {
      await writer(emit);
    }
  }

  BackupPlan(
    String owner,
    String scope,
    List<Map<String, dynamic>> items,
    WriteClip streamClip,
  ) {
    final result = _Result();
    final fingerprint = sha256.startChunkedConversion(result);
    void literal(String text) {
      final bytes = utf8.encode(text);
      _length += bytes.length;
      fingerprint.add(bytes);
      _writers.add((send) => send(bytes));
    }

    literal(
      '{"owner":${jsonEncode(owner)},"scope":${jsonEncode(scope)},"items":[',
    );
    for (final (index, row) in items.indexed) {
      final meta = Map<String, dynamic>.of(row);
      final photo = meta.remove('photo') as String?;
      final json = jsonEncode(meta);
      literal('${index == 0 ? "" : ","}${json.substring(0, json.length - 1)}');
      if (photo != null) {
        // The snapshot has checked the Base64 and bound its hash into the metadata.
        if (meta['photoHash'] == null) throw const FormatException();
        literal(',"photo":"');
        _length += photo.length;
        _writers.add((send) async {
          for (int start = 0; start < photo.length; start += 65536) {
            await send(
              ascii.encode(
                photo.substring(start, min(start + 65536, photo.length)),
              ),
            );
          }
        });
        literal('"');
      }
      if (meta['video'] != null || meta['videoBytes'] != null) {
        final size = meta['videoBytes'];
        if (size is! int || size < 12 || meta['video'] is! String) {
          throw MissingOriginals(['第${index + 1}篇 · 视频大小或摘要缺失']);
        }
        literal(',"clip":"');
        _length += 4 * ((size + 2) ~/ 3);
        _writers.add((send) async {
          try {
            await streamClip(meta, send);
          } on FormatException {
            throw MissingOriginals(['第${index + 1}篇 · 视频缺块或摘要不符']);
          }
        });
        literal('"');
      }
      literal('}');
      archiveParts(scope, length);
    }
    literal(']}');
    archiveParts(scope, length);
    fingerprint.close();
    stamp = result.value;
  }
}

Future<void> createArchive(
  String owner,
  String scope,
  String code,
  Uint8List data,
  SendBlock send,
  Future<bool> Function() current,
) => transferArchive(
  owner,
  scope,
  code,
  data.length,
  (emit) => emit(data),
  send,
  current,
);

// Only sealed personal blocks survive a process restart. The ticket lives
// in device-only secure storage, separate from the encrypted spool.
class ResumeFile {
  ResumeFile(this.directory, this.ticket, this.save);
  final Directory directory;
  final String? ticket;
  final Future<void> Function(String) save;
  File file(String id) => File('${directory.path}/daily-$id');
  Future<void> discard() async {
    if (ticket == null) return;
    final old = file(jsonDecode(ticket!)['id'] as String);
    if (await old.exists()) await old.delete();
  }
}

Future<BackupInfo> transferArchive(
  String owner,
  String scope,
  String code,
  int length,
  Future<void> Function(EmitBytes) write,
  SendBlock send,
  Future<bool> Function() current, {
  bool Function()? active,
  ResumeFile? resume,
}) async {
  final total = archiveParts(scope, length);
  final size = _plainSize(scope);
  final clearResult = _Result(), wireResult = _Result();
  final clear = sha256.startChunkedConversion(clearResult);
  final wire = sha256.startChunkedConversion(wireResult);
  final pending = Uint8List(size);
  final family = <Uint8List>[];
  int used = 0, received = 0;
  File? spool;
  RandomAccessFile? file;
  void check() {
    if (active?.call() == false) throw StateError('cancelled');
  }

  Future<void> flush() async {
    check();
    final part = Uint8List.sublistView(pending, 0, used);
    clear.add(part);
    if (file != null) {
      final sealed = await sealCopy(part, code);
      wire.add(sealed);
      await file!.writeFrom(sealed);
    } else {
      wire.add(part);
      family.add(Uint8List.fromList(part));
    }
    used = 0;
  }

  Future<void> emit(List<int> bytes) async {
    check();
    received += bytes.length;
    if (received > length) throw const FormatException();
    for (int pos = 0; pos < bytes.length;) {
      final n = min(bytes.length - pos, size - used);
      pending.setRange(used, used + n, bytes, pos);
      used += n;
      pos += n;
      if (used == size) await flush();
    }
  }

  final id = const Uuid().v4();
  try {
    if (scope == '个人') {
      spool =
          resume?.file(id) ??
          File('${Directory.systemTemp.path}/yy-sealed-$id');
      await spool.create(exclusive: true);
      file = await spool.open(mode: FileMode.write);
      // Both mobile platforms keep an unlinked descriptor alive until close,
      // including when the OS kills the app during packaging.
      if (resume == null && (Platform.isAndroid || Platform.isIOS)) {
        await spool.delete();
      }
    }
    await write(emit);
    if (received != length) throw const FormatException();
    if (used != 0) await flush();
    clear.close();
    wire.close();
    await file?.setPosition(0);
    final fresh = BackupInfo(
      archive: id,
      scope: scope,
      total: total,
      digest: wireResult.value.toString(),
      created: 0,
    );
    check();
    try {
      var info = fresh;
      String stored = '';
      bool ready = false;
      if (resume != null) {
        final previous = resume.ticket == null
            ? null
            : jsonDecode(resume.ticket!);
        final hash = clearResult.value.toString();
        if (previous != null && previous['hash'] == hash) {
          info = BackupInfo(
            archive: previous['id'] as String,
            scope: scope,
            total: total,
            digest: previous['digest'] as String,
            created: 0,
          );
          final status = await send(_request(info, owner, 'status', 0));
          ready = status.ready;
          stored = status.data;
          if (!RegExp('^[01]{$total}\$').hasMatch(stored)) {
            throw const FormatException();
          }
          if (!ready && file != null) {
            final cache = resume.file(info.archive);
            if (await cache.exists() &&
                (await sha256.bind(cache.openRead()).first).toString() ==
                    info.digest) {
              await file.close();
              file = await cache.open();
            } else {
              // Never append fresh random ciphertext to an older archive.
              // A failed probe/cancel must leave the original ticket intact.
              final receipt = await send(_request(info, owner, 'cancel', 0));
              ready = receipt.ready;
              if (!ready) {
                info = fresh;
                stored = '';
              }
            }
          }
        }
        if (identical(info, fresh)) {
          await file?.flush();
          await resume.save(
            jsonEncode({'hash': hash, 'id': id, 'digest': info.digest}),
          );
          spool = null;
          await resume.discard();
        }
      }
      for (int i = 0; !ready && i < total; i++) {
        check();
        final bytes = file == null
            ? family[i]
            : await file.read(min(size, length - i * size) + 28);
        if (file != null && bytes.length != min(size, length - i * size) + 28) {
          throw const FormatException();
        }
        if (stored.isNotEmpty && stored[i] == '1') continue;
        await send(_request(info, owner, 'put', i, base64Encode(bytes)));
      }
      if (!await current()) throw StateError('scope');
      final commit = _request(info, owner, 'commit', 0);
      if (!ready) {
        try {
          await send(commit);
        } catch (_) {
          if (resume != null || !await current()) rethrow;
          await send(commit);
        }
      }
      if (await verifyArchive(info, owner, code, send) != clearResult.value ||
          !await current()) {
        throw StateError('stale');
      }
      if (resume != null && scope == '个人') {
        final cache = resume.file(info.archive);
        if (await cache.exists()) await cache.delete();
      }
      return info;
    } catch (_) {
      if (resume != null) rethrow;
      try {
        await send(_request(fresh, owner, 'cancel', 0));
      } catch (_) {}
      rethrow;
    }
  } finally {
    try {
      await file?.close();
    } finally {
      if (spool != null && await spool.exists()) await spool.delete();
    }
  }
}

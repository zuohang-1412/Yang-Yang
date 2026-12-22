import "../api/client.g.dart";

import "package:uuid/uuid.dart";

import "dart:typed_data";
import 'dart:convert';
import 'dart:math';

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

Future<void> createArchive(
  String owner,
  String scope,
  String code,
  Uint8List data,
  SendBlock send,
  Future<bool> Function() current,
) async {
  const size = 256 * 1024 - 28;
  if (data.isEmpty || data.length > 320 * size) throw const FormatException();
  final blocks = <List<int>>[];
  for (int offset = 0; offset < data.length; offset += size) {
    final chunk = Uint8List.sublistView(
      data,
      offset,
      min(offset + size, data.length),
    );
    blocks.add(scope == '个人' ? await sealCopy(chunk, code) : chunk);
  }
  final digest = await sha256.bind(Stream.fromIterable(blocks)).single;
  final info = BackupInfo(
    archive: const Uuid().v4(),
    scope: scope,
    total: blocks.length,
    digest: digest.toString(),
    created: 0,
  );
  try {
    for (int i = 0; i < blocks.length; i++) {
      await send(_request(info, owner, 'put', i, base64Encode(blocks[i])));
    }
    blocks.clear();
    if (!await current()) throw StateError('scope');
    final commit = _request(info, owner, 'commit', 0);
    try {
      await send(commit);
    } catch (_) {
      if (!await current()) rethrow;
      await send(commit);
    }
    if (await verifyArchive(info, owner, code, send) != sha256.convert(data) ||
        !await current()) {
      throw StateError('stale');
    }
  } catch (_) {
    try {
      await send(_request(info, owner, 'cancel', 0));
    } catch (_) {}
    rethrow;
  }
}

class MissingOriginals implements Exception {
  const MissingOriginals(this.reasons);
  final List<String> reasons;
}

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:xml/xml.dart';

import 'nas_store.dart';

typedef Guard = Future<bool> Function();

class NoSpace implements Exception {}

extension MigrationIO on NasStore {
  Future<Uint8List> request(
    String method,
    String name,
    int limit,
    Guard guard, {
    List<int>? body,
    String? replace,
  }) async {
    if (!await guard()) throw StateError('scope');
    final client = HttpClient()..autoUncompress = false;
    Future<Uint8List> run() async {
      final req = await client.openUrl(method, folder.resolve(name));
      req.followRedirects = false;
      req.headers.set(
        'Authorization',
        'Basic ${base64Encode(utf8.encode('$user:$password'))}',
      );
      req.headers.set('Cache-Control', 'no-cache');
      if (method == 'PROPFIND') {
        req.headers.set('Depth', '0');
        req.headers.contentType = ContentType('application', 'xml');
      } else if (method == 'PUT') {
        req.headers.set(
          replace == null ? 'If-None-Match' : 'If-Match',
          replace ?? '*',
        );
      }
      if (body != null) {
        if (!await guard()) throw StateError('scope');
        req.contentLength = body.length;
        req.add(body);
      }
      final response = await req.close();
      final code = response.statusCode;
      if (code == 507) throw NoSpace();
      if (method == 'GET' && code == 404) throw const NasMissing();
      if (!(switch (method) {
        'GET' => code == 200,
        'PUT' => [200, 201, 204, 412].contains(code),
        _ => code == 207,
      })) {
        throw const HttpException('migration');
      }
      final buffer = BytesBuilder(copy: false);
      await for (final bytes in response) {
        if (buffer.length + bytes.length > limit) throw const FormatException();
        buffer.add(bytes);
      }
      if (!await guard()) throw StateError('scope');
      final data = buffer.takeBytes();
      if (method == 'GET' &&
          sha256.convert(data).toString() != name.split('-').last) {
        throw Damaged(response.headers.value('etag'));
      }
      return data;
    }

    try {
      return await run().timeout(const Duration(seconds: 30));
    } finally {
      client.close(force: true);
    }
  }

  Future<int> available(Guard guard) async {
    final data = await request(
      'PROPFIND',
      '',
      65536,
      guard,
      body: utf8.encode(
        '<D:propfind xmlns:D="DAV:"><D:prop><D:quota-available-bytes/></D:prop></D:propfind>',
      ),
    );
    final doc = XmlDocument.parse(utf8.decode(data));
    final prop = doc
        .findAllElements('propstat', namespaceUri: 'DAV:')
        .where(
          (e) => e
              .getElement('status', namespaceUri: 'DAV:')!
              .innerText
              .contains(' 200 '),
        )
        .single;
    final n = int.parse(
      prop
          .findAllElements('quota-available-bytes', namespaceUri: 'DAV:')
          .single
          .innerText,
    );
    if (n < 0) throw const FormatException();
    return n;
  }

  String block(String owner, String kind, String digest) =>
      'yy135-${sha256.convert(utf8.encode(owner))}-${kind == '视频' ? 'v' : 'p'}-$digest';

  Future<Uint8List> readOriginal(
    String owner,
    Original ref,
    Guard guard,
  ) async {
    if (folder.toString() != ref.folder) throw StateError('target');
    final all = BytesBuilder(copy: false);
    for (final hash in ref.parts) {
      final data = await request(
        'GET',
        block(owner, ref.kind, hash),
        ref.size - all.length,
        guard,
      );
      all.add(data);
    }
    final bytes = all.takeBytes();
    if (bytes.length != ref.size ||
        sha256.convert(bytes).toString() != ref.hash ||
        !await guard()) {
      throw const FormatException();
    }
    return bytes;
  }
}

class Damaged implements Exception {
  final String? tag;
  Damaged(this.tag);
}

class Original {
  final String folder, kind, hash;
  final int size;
  final List<String> parts;
  Original(this.folder, this.kind, this.hash, this.size, this.parts);
  String encode() => jsonEncode([folder, kind, hash, size, parts]);
  factory Original.decode(String value) {
    final a = jsonDecode(value);
    return Original(a[0], a[1], a[2], a[3], List<String>.from(a[4]));
  }
}

extension MovedIntegrity on NasStore {
  Future<String> inspectMoved(String owner, Original ref, Guard guard) async {
    try {
      await readOriginal(owner, ref, guard);
      return '一致';
    } on NasMissing {
      return '缺件';
    } on Damaged {
      return '损坏';
    } on FormatException {
      return '损坏';
    } on SocketException {
      return '离线';
    } on HttpException {
      return '权限或响应异常';
    }
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

typedef NasSource = Future<void> Function(
  Future<void> Function(List<int>) emit,
);

class NasStore {
  final Uri folder;
  final String user, password;
  NasStore(this.folder, this.user, this.password) {
    if (!(folder.scheme == 'https' ||
            kDebugMode &&
                folder.scheme == 'http' &&
                folder.host == '127.0.0.1') ||
        folder.host.isEmpty ||
        folder.userInfo.isNotEmpty ||
        folder.hasQuery ||
        folder.hasFragment ||
        !folder.path.endsWith('/') ||
        user.isEmpty ||
        user.contains(':') ||
        password.isEmpty) {
      throw const FormatException();
    }
  }

  Future<void> transfer(
    String owner,
    String kind,
    String hash,
    int size,
    Future<bool> Function() allowed, {
    NasSource? write,
  }) async {
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(hash) || size <= 0) {
      throw const FormatException();
    }
    final namespace = sha256.convert(utf8.encode(owner));
    final target = folder.resolve(
      'yy-$namespace-${kind == '视频' ? 'video' : 'photo'}-$hash',
    );
    final client = HttpClient()
      ..autoUncompress = false
      ..connectionTimeout = const Duration(seconds: 6);
    Future<void> check() async {
      if (!await allowed()) throw StateError('revoked');
    }

    Future<HttpClientRequest> open(String method) async {
      await check();
      final request = await client.openUrl(method, target);
      request.followRedirects = false;
      request.headers.set(
        'Authorization',
        'Basic ${base64Encode(utf8.encode('$user:$password'))}',
      );
      return request;
    }

    Future<void> run() async {
      if (write != null) {
        final put = await open('PUT');
        put.contentLength = size;
        put.headers.set('If-None-Match', '*');
        await write((chunk) async {
          await check();
          put.add(chunk);
          await put.flush();
        });
        final result = await put.close();
        if (![200, 201, 204, 412].contains(result.statusCode)) {
          throw const HttpException('write');
        }
        await result.drain<void>();
      }
      final get = await open('GET');
      get.headers.set('Cache-Control', 'no-cache');
      final response = await get.close();
      if (response.statusCode == 404) throw const NasMissing();
      if (response.statusCode != 200) throw const HttpException('read');
      int count = 0;
      final digest = await sha256
          .bind(
            response.map((part) {
              count += part.length;
              if (count > size) throw const FormatException();
              return part;
            }),
          )
          .single;
      await check();
      if (count != size || digest.toString() != hash) {
        throw const FormatException();
      }
    }

    try {
      await run().timeout(const Duration(minutes: 5));
    } finally {
      client.close(force: true);
    }
  }
}

class NasMissing extends HttpException {
  const NasMissing() : super('missing');
}

extension Integrity on NasStore {
  String get directory => folder
      .replace(
        pathSegments: folder.normalizePath().pathSegments.where(
          (p) => p.isNotEmpty,
        ),
      )
      .toString();

  Future<String> inspect(
    String owner,
    String kind,
    String hash,
    int size,
    Future<bool> Function() allowed,
  ) async {
    try {
      await transfer(owner, kind, hash, size, allowed);
      return '一致';
    } on NasMissing {
      return '缺件';
    } on FormatException {
      return '损坏';
    } on SocketException {
      return '离线';
    } on TimeoutException {
      return '离线';
    } on HttpException {
      return '权限或响应异常';
    } on HandshakeException {
      return '证书或连接异常';
    }
  }
}

Duration integrityRemaining(Duration elapsed) {
  const ttl = Duration(minutes: 5);
  return elapsed >= ttl ? Duration.zero : ttl - elapsed;
}

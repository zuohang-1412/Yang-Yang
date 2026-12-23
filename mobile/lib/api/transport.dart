import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

class ApiFailure implements Exception {
  const ApiFailure(this.code);
  final String code;
}

class Transport {
  Transport([this._client]);

  static const origin = String.fromEnvironment(
    'YY_API_ORIGIN',
    defaultValue: kDebugMode ? 'http://127.0.0.1:18742' : '',
  );

  // Allow plaintext only for the local debug server. Never retry a failed HTTPS request over HTTP.
  static Uri endpoint(String origin, String path) {
    final base = Uri.tryParse(origin);
    if (base == null ||
        base.host.isEmpty ||
        base.userInfo.isNotEmpty ||
        base.hasQuery ||
        base.hasFragment ||
        (base.path.isNotEmpty && base.path != '/') ||
        !(base.scheme == 'https' ||
            (kDebugMode &&
                base.scheme == 'http' &&
                base.host == '127.0.0.1'))) {
      throw const ApiFailure('disabled');
    }
    return base.replace(path: path);
  }

  // 无会话时不需要网络。首次创建客户端也可能因离线而失败。
  http.Client? _client;
  bool _closed = false;

  void close() {
    _closed = true;
    _client?.close();
  }

  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    final request = http.Request(method, endpoint(origin, path))
      ..followRedirects = false;
    if (token != null) request.headers['Authorization'] = 'Bearer $token';
    if (body != null) {
      request.headers['Content-Type'] = 'application/json; charset=utf-8';
      request.body = jsonEncode(body);
    }
    try {
      if (_closed) throw const ApiFailure('network');
      final client = _client ??= http.Client();
      final response = await client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(const Duration(seconds: 10));
      if (response.statusCode == 204) return {};
      final data =
          jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
      if (response.statusCode != 200) {
        throw ApiFailure(data['code'] as String? ?? 'service_error');
      }
      return data;
    } on TimeoutException {
      throw const ApiFailure('network');
    } on SocketException {
      throw const ApiFailure('network');
    } on http.ClientException {
      throw const ApiFailure('network');
    } on FormatException {
      throw const ApiFailure('service_error');
    }
  }
}

Future<void> uploadVideo(
  String token,
  Map<String, dynamic> grant,
  Uri? clip, {
  List<int>? cover,
}) async {
  final preview = grant['version'] == 0 && grant['access'] == 'preview';
  if (preview != (cover != null) ||
      (clip != null && grant['access'] != 'original')) {
    throw const FormatException();
  }
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    final request = await client.postUrl(
      Transport.endpoint(Transport.origin, '/v1/photos/videos/change'),
    );
    request.followRedirects = false;
    request.headers.set('Authorization', 'Bearer $token');
    request.headers.set('X-Grant', jsonEncode(grant));
    if (cover != null) {
      request.contentLength = cover.length;
      request.add(cover);
    } else if (clip != null) {
      if (clip.host != '127.0.0.1') throw const FormatException();
      final source = await client.getUrl(clip);
      source.followRedirects = false;
      final response = await source.close();
      if (response.statusCode != 200) throw const ApiFailure('network');
      request.contentLength = response.contentLength;
      await request.addStream(response.timeout(const Duration(seconds: 15)));
    }
    final result = await request.close().timeout(const Duration(seconds: 30));
    await result.drain<void>();
    if (result.statusCode != 200) throw const ApiFailure('video_upload');
  } on IOException {
    throw const ApiFailure('network');
  } on TimeoutException {
    throw const ApiFailure('network');
  } finally {
    client.close(force: true);
  }
}

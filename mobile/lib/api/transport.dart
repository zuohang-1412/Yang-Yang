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
  Transport(this._client);

  final http.Client _client;

  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    // 仅调试构建能连接本机模拟服务。Android 通过 adb reverse 连接。
    if (!kDebugMode) throw const ApiFailure('disabled');
    final request = http.Request(method, Uri.http('127.0.0.1:18742', path))
      ..followRedirects = false;
    if (token != null) request.headers['Authorization'] = 'Bearer $token';
    if (body != null) {
      request.headers['Content-Type'] = 'application/json; charset=utf-8';
      request.body = jsonEncode(body);
    }
    try {
      final response = await _client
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

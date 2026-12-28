import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:yangyang/features/account_storage.dart';
import 'package:yangyang/features/anniversary.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

// 每个测试从独立的旧版存储开始。账号模式通过正式的导入、读取和写入接口。
final _snapshots = <String, ({int version, String payload})>{};
const _vault = FlutterSecureStorage();

Future<void> seedAnniversaries(Map<String, String> values) async {
  FlutterSecureStorage.setMockInitialValues(values);
  if (!serverRecordsEnabled) return;
  _snapshots.clear();
  await _signIn('A');
  // Transport 首次请求时创建客户端，并在本文件的后续请求中复用它。
  await http.runWithClient(
    () => migrateAccountAnniversaries('A'),
    () => MockClient(_respond),
  );
}

Future<void> _signIn(String owner) async {
  final token = 'fixture-$owner';
  await _vault.write(key: IdentityRepository.sessionKey, value: token);
  await _vault.write(
    key: IdentityRepository.bindingKey,
    value: '${sha256.convert(utf8.encode(token))}:$owner',
  );
}

Future<T> asOtherAccount<T>(Future<T> Function() read) async {
  if (!serverRecordsEnabled) return read();
  await _signIn('B');
  try {
    return await read();
  } finally {
    await _signIn('A');
  }
}

Future<http.Response> _respond(http.Request request) async {
  final auth = request.headers['Authorization'];
  if (auth != 'Bearer fixture-A' && auth != 'Bearer fixture-B') {
    return http.Response('{"code":"sign_in_required"}', 401);
  }
  final current =
      _snapshots[auth] ??
      (version: 0, payload: '{"past":{},"seen":[],"extra":[]}');
  final route = '${request.method} ${request.url.path}';
  switch (route) {
    case 'POST /v1/me/anniversaries/import':
    case 'PUT /v1/me/anniversaries':
      final data = jsonDecode(utf8.decode(request.bodyBytes));
      if (data['version'] != current.version) {
        return http.Response('{"code":"record_changed"}', 409);
      }
      _snapshots[auth!] = (
        version: current.version + 1,
        payload: data['payload'] as String,
      );
    case 'GET /v1/me/anniversaries':
      break;
    default:
      throw StateError('未预期的纪念日请求 $route');
  }
  final state = _snapshots[auth] ?? current;
  return http.Response.bytes(
    utf8.encode(
      jsonEncode({'version': state.version, 'payload': state.payload}),
    ),
    200,
  );
}

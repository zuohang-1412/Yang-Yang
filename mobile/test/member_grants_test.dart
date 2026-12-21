import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/visibility.dart';

class _Requests extends Transport {
  _Requests(this.failure);
  final Exception? failure;
  final paths = <String>[];

  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    paths.add(path);
    expect(token, 'session');
    expect(method, 'POST');
    if (path == '/v1/life/check') {
      expect(body, check.toJson());
      expect(body!.containsKey('content'), isFalse);
      if (failure != null) throw failure!;
      return body;
    }
    expect(body, {...check.toJson(), 'content': '虚构正文'});
    return {'items': [], 'scopes': []};
  }
}

const check = LifeCheck(
  author: '甲',
  family: '家',
  rosterVersion: 2,
  record: '记录',
  version: 3,
  readers: [LifeReader(publicId: '乙')],
);

void main() {
  for (final failure in [
    const ApiFailure('scope_changed'),
    const SocketException('offline'),
    null,
  ]) {
    test('预检 ${failure.runtimeType} 时按顺序核对正文请求数', () async {
      final requests = _Requests(failure);
      final result = sendCheckedLife(
        ApiClient(requests),
        'session',
        check,
        '虚构正文',
        () => true,
      );
      if (failure == null) {
        await result;
        expect(requests.paths, ['/v1/life/check', '/v1/life']);
      } else {
        await expectLater(result, throwsA(same(failure)));
        expect(requests.paths, ['/v1/life/check']);
      }
    });
  }
  test('预检后换号或切家不传正文', () async {
    final requests = _Requests(null);
    await expectLater(
      sendCheckedLife(
        ApiClient(requests),
        'session',
        check,
        '虚构正文',
        () => false,
      ),
      throwsStateError,
    );
    expect(requests.paths, ['/v1/life/check']);
  });
}

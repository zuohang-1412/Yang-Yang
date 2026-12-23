import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/nas_store.dart';

void main() {
  test('仅允许 HTTPS 专用目录和调试回环', () {
    for (final url in [
      'http://nas.local/',
      'https://name:pass@nas/',
      'https://nas/file',
      'https://nas/?x=1',
    ]) {
      expect(
        () => NasStore(Uri.parse(url), 'user', 'sample'),
        throwsFormatException,
      );
    }
  });
  test('断开重连、隔离、不可覆盖、拒绝跳转和撤权', () async {
    final files = <String, List<int>>{};
    var redirect = false, calls = 0;
    Future<HttpServer> start(int port) async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
      server.listen((r) async {
        calls++;
        final key = r.uri.path;
        if (redirect) {
          r.response.statusCode = 302;
          r.response.headers.set('location', '/other');
        } else if (r.method == 'PUT') {
          expect(r.headers.value('if-none-match'), '*');
          final bytes = await r.expand((p) => p).toList();
          if (files.containsKey(key)) {
            r.response.statusCode = 412;
          } else {
            files[key] = bytes;
            r.response.statusCode = 201;
          }
        } else if (files.containsKey(key)) {
          r.response.add(files[key]!);
        } else {
          r.response.statusCode = 404;
        }
        await r.response.close();
      });
      return server;
    }

    final server = await start(0);
    final port = server.port;
    final store = NasStore(
      Uri.parse('http://127.0.0.1:$port/'),
      'test',
      'sample',
    );
    final data = [1, 2, 3, 255];
    Future<void> run(String owner, {bool write = false, bool allowed = true}) =>
        store.transfer(
          owner,
          '照片',
          sha256.convert(data).toString(),
          data.length,
          () async => allowed,
          write: write ? (emit) => emit(data) : null,
        );
    await run('A', write: true);
    expect(files.values.single, data);
    await server.close(force: true);
    await expectLater(run('A'), throwsA(isA<SocketException>()));
    final again = await start(port);
    addTearDown(() => again.close(force: true));
    await run('A');
    await expectLater(run('B'), throwsA(isA<HttpException>()));
    await run('B', write: true);
    expect(files.length, 2);
    files.values.first[0] = 0;
    await expectLater(run('A', write: true), throwsFormatException);
    expect(files.values.first.first, 0);
    redirect = true;
    final before = calls;
    await expectLater(run('B'), throwsA(isA<HttpException>()));
    await expectLater(run('B', write: true, allowed: false), throwsStateError);
    expect(calls, before + 1);
  });
}

import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/migration.dart';
import 'package:yangyang/features/nas_store.dart';

void main() {
  test('文字版本不改变媒体身份，换照片或视频不沿用原件', () {
    final row = {'id': 'a', 'version': 1, 'photo': 'AQ==', 'video': 'old'};
    for (final kind in ['照片', '视频']) {
      final key = sourceKey(row, kind);
      expect(sourceKey({...row, 'version': 2}, kind), key);
      expect(
        sourceKey({...row, 'photo': 'Ag==', 'video': 'new'}, kind),
        isNot(key),
      );
      expect(sourceKey({...row, 'id': 'b'}, kind), isNot(key));
    }
  });
  test('分块引用按人隔离，撤权后不请求下一块，旧整件不能替代损坏分块', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final folder = Uri.parse('http://127.0.0.1:${server.port}/dav/');
    final store = NasStore(folder, 'sample', 'virtual');
    String hash(List<int> bytes) => sha256.convert(bytes).toString();
    final chunks = [
      [1, 2],
      [3],
    ];
    final original = Original(
      folder.toString(),
      '视频',
      hash([1, 2, 3]),
      3,
      chunks.map(hash).toList(),
    );
    final ref = Original.decode(original.encode());
    final keys = [for (final b in chunks) store.block('A', '视频', hash(b))];
    var calls = 0, corrupt = false;
    server.listen((r) async {
      calls++;
      final i = keys.indexOf(r.uri.pathSegments.last);
      if (i < 0) {
        r.response.statusCode = 404;
      } else {
        r.response.add(corrupt && i == 0 ? [2, 1] : chunks[i]);
      }
      await r.response.close();
    });
    await expectLater(
      store.readOriginal('A', ref, () async => calls == 0),
      throwsStateError,
    );
    expect(calls, 1);
    expect(await store.readOriginal('A', ref, () async => true), [1, 2, 3]);
    expect(await store.inspectMoved('B', ref, () async => true), '缺件');
    corrupt = true;
    expect(await store.inspectMoved('A', ref, () async => true), '损坏');
    expect(calls, 5);
  });
  test('容量缺失或服务器拒绝写入时停止', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final store = NasStore(
      Uri.parse('http://127.0.0.1:${server.port}/'),
      'sample',
      'virtual',
    );
    server.listen((r) async {
      await r.drain<void>();
      r.response.statusCode = r.method == 'PUT' ? 507 : 207;
      r.response.write('<multistatus xmlns="DAV:"/>');
      await r.response.close();
    });
    await expectLater(store.available(() async => true), throwsStateError);
    await expectLater(
      store.request(
        'PUT',
        store.block('A', '照片', sha256.convert([1]).toString()),
        10,
        () async => true,
        body: [1],
      ),
      throwsA(isA<NoSpace>()),
    );
  });
}

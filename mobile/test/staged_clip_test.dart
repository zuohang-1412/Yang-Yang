import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/diary_store.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  tearDown(() {
    messenger.setMockMethodCallHandler(clipChannel, null);
    messenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      null,
    );
  });

  test('照片按选择顺序返回，限制剩余额度，取消或超限不会部分提交', () async {
    final photos = [
      Uint8List.fromList([5]),
      Uint8List.fromList([2]),
    ];
    var cancelled = false;
    final limits = <int>[];
    messenger.setMockMethodCallHandler(clipChannel, (call) async {
      expect(call.method, 'pickJournalMedia');
      limits.add(call.arguments as int);
      return cancelled ? null : photos;
    });
    expect(
      (await pickJournalMedia(limit: 99))
          .cast<PickedPhoto>()
          .map((p) => p.bytes),
      photos,
    );
    expect(
      (await pickJournalMedia(limit: 2))
          .cast<PickedPhoto>()
          .map((p) => p.bytes),
      photos,
    );
    await expectLater(pickJournalMedia(limit: 1), throwsFormatException);
    cancelled = true;
    expect(await pickJournalMedia(), isEmpty);
    expect(await pickJournalMedia(limit: 0), isEmpty);
    expect(limits, [9, 2, 1, 9]);
  });

  test('混选保留顺序，整批无效时释放所有视频，含未解析的后续项', () async {
    final a = {'id': 'first', 'size': 12};
    final b = {'id': 'last', 'size': clipLimit};
    final photo = Uint8List.fromList([42]);
    var result = <Object>[a, photo, b];
    final closed = <String>[];
    messenger.setMockMethodCallHandler(clipChannel, (call) async {
      if (call.method == 'pickJournalMedia') return result;
      expect(call.method, 'closeStagedVideo');
      closed.add(call.arguments as String);
      return null;
    });
    final items = await pickJournalMedia();
    expect((items.first as StagedClip).size, 12);
    expect((items[1] as PickedPhoto).bytes, photo);
    expect((items.last as StagedClip).size, clipLimit);
    expect(closed, isEmpty);
    for (final item in items.whereType<StagedClip>()) {
      await item.close();
    }
    expect(closed, ['first', 'last']);
    closed.clear();
    await expectLater(pickJournalMedia(limit: 2), throwsFormatException);
    expect(closed, unorderedEquals(['first', 'last']));
    closed.clear();
    result = [
      a,
      {'id': 'broken', 'size': clipLimit + 1},
      b,
    ];
    await expectLater(
      pickJournalMedia(),
      throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'size')),
    );
    expect(closed, unorderedEquals(['first', 'broken', 'last']));
    closed.clear();
    result = [a, a, b];
    await expectLater(pickJournalMedia(), throwsFormatException);
    expect(closed, unorderedEquals(['first', 'last']));
  });

  test('选视频和预览不写记录，失败可从头重试，保存后释放同一暂存句柄', () async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    messenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (call) async => dir.path,
    );
    FlutterSecureStorage.setMockInitialValues({});
    const owner = '虚构暂存视频';
    final source = Uint8List(131075)
      ..setRange(4, 8, 'ftyp'.codeUnits)
      ..setRange(131071, 131075, [5, 1, 8, 9]);
    var closed = 0;
    final starts = <int>[];
    messenger.setMockMethodCallHandler(clipChannel, (call) async {
      switch (call.method) {
        case 'pickJournalMedia':
          return [
            {'id': 'sample', 'size': source.length},
          ];
        case 'readStagedVideo':
          final args = call.arguments as Map;
          expect(args['id'], 'sample');
          final offset = args['offset'] as int;
          final length = args['length'] as int;
          expect(length, inInclusiveRange(1, 131072));
          starts.add(offset);
          return source.sublist(offset, offset + length);
        case 'closeStagedVideo':
          expect(call.arguments, 'sample');
          closed++;
          return null;
        default:
          fail('意外的媒体调用 ${call.method}');
      }
    });
    final video = (await pickJournalMedia()).single as StagedClip;
    expect(starts, isEmpty);
    expect(await diaryRows(owner), isEmpty);
    var active = true;
    await video.preview((url) async {
      final client = _Loopback().createHttpClient(null);
      try {
        final request = await client.getUrl(url);
        request.headers.set('range', 'bytes=131071-131073');
        final response = await request.close();
        expect(response.statusCode, 206);
        expect(await response.expand((e) => e).toList(), [5, 1, 8]);
        active = false;
        final denied = await (await client.getUrl(url)).close();
        expect(denied.statusCode, 404);
        await denied.drain<void>();
      } finally {
        client.close(force: true);
      }
    }, () => active);
    expect(starts, [131071]);
    expect(await diaryRows(owner), isEmpty);

    Future<List<Map<String, dynamic>>> save(ClipViewer probe) => diaryRows(
      owner,
      appendActive: () => true,
      append: {
        'author': owner,
        'kind': '时光日记',
        'body': '',
        'time': '2026-12-22T00:00:00',
        '_clip': probe,
        '_stagedClip': video,
      },
    );
    await expectLater(
      save((_) async => throw StateError('decode')),
      throwsStateError,
    );
    expect(await diaryRows(owner), isEmpty);
    final row = (await save((_) async {})).single;
    expect(row['video'], sha256.convert(source).toString());
    expect(row['videoBytes'], source.length);
    expect(row.containsKey('_stagedClip'), isFalse);
    expect(starts, [131071, 0, 131072, 0, 131072]);
    await video.close();
    await video.close();
    expect(closed, 1);
    await expectLater(
      video.preview((_) async {}, () => true),
      throwsStateError,
    );
    await expectLater(save((_) async {}), throwsStateError);
    expect(await diaryRows(owner), hasLength(1));
  });

  test('取消选择返回空，放弃暂存直接释放，无需读取原片', () async {
    var cancel = true;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(clipChannel, (call) async {
      calls.add(call.method);
      if (call.method == 'pickJournalMedia' && !cancel) {
        return [
          {'id': 'discard', 'size': 100},
        ];
      }
      return null;
    });
    expect(await pickJournalMedia(), isEmpty);
    cancel = false;
    final video = (await pickJournalMedia()).single as StagedClip;
    await video.close();
    expect(calls, ['pickJournalMedia', 'pickJournalMedia', 'closeStagedVideo']);
  });

  test('共享原片仅在有效期间按请求范围返回，关闭后回环端口失效', () async {
    final bytes = Uint8List(131076)..setRange(131072, 131076, [9, 7, 5, 3]);
    final client = _Loopback().createHttpClient(null);
    addTearDown(() => client.close(force: true));
    late Uri url;
    var allowed = true;
    await serveSharedClip(bytes, () => allowed, (address) async {
      url = address;
      expect(url.host, '127.0.0.1');
      final request = await client.getUrl(url);
      request.headers.set('range', 'bytes=2-');
      final response = await request.close();
      expect(response.statusCode, 206);
      expect(response.headers.value('cache-control'), 'no-store');
      expect(
        (await sha256.bind(response).single),
        sha256.convert(bytes.sublist(2)),
      );
      allowed = false;
      final denied = await (await client.getUrl(url)).close();
      expect(denied.statusCode, 404);
      await denied.drain<void>();
    });
    await expectLater(
      Socket.connect(url.host, url.port),
      throwsA(isA<SocketException>()),
    );
  });
}

class _Loopback extends HttpOverrides {}

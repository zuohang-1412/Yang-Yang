import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/offline_record.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('短视频分块同事务保存，异常回滚，回收站和永久清除', () async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final messenger = binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (call) async => dir.path,
    );
    FlutterSecureStorage.setMockInitialValues({});
    const owner = '虚构短片113';
    await diaryRows(owner);
    final key = (await const FlutterSecureStorage().readAll()).values.single;
    int chunks() {
      final db = sqlite3.open(dir.listSync().single.path);
      try {
        db.execute("PRAGMA key = '$key'");
        return db
                .select('SELECT count(*) FROM journal_clip')
                .single
                .values
                .single
            as int;
      } finally {
        db.close();
      }
    }

    Future<bool> ok() async => true;
    for (final mode in [
      'oversize',
      'space',
      'interrupted',
      'account',
      'family',
      'unsupported',
      'corrupt',
      'valid',
    ]) {
      var active = true;
      var remaining = mode == 'oversize' ? clipLimit + 1 : 131073;
      messenger.setMockMethodCallHandler(clipChannel, (call) async {
        if (remaining == 1) {
          if (mode == 'space' || mode == 'interrupted') {
            throw PlatformException(code: mode);
          }
          if (mode == 'account') active = false;
        }
        final size = remaining.clamp(0, 131072);
        remaining -= size;
        final data = Uint8List(size);
        if (size >= 12 && mode != 'unsupported') {
          data.setRange(4, 8, 'ftyp'.codeUnits);
        }
        if (size > 0) {
          data[size - 1] = size == 1 ? 42 : 17;
        }
        return data;
      });
      Future<void> view(Uri url) async {
        if (mode == 'family') active = false;
        if (mode == 'corrupt') throw StateError('decode');
        if (mode != 'valid') return;
        final client = _Loopback().createHttpClient(null);
        try {
          final request = await client.getUrl(url);
          request.headers.set('range', 'bytes=131071-131072');
          final response = await request.close();
          expect(response.statusCode, 206);
          expect(
            response.headers.value('content-range'),
            'bytes 131071-131072/131073',
          );
          expect(await response.expand((e) => e).toList(), [17, 42]);
        } finally {
          client.close(force: true);
        }
      }

      final result = diaryRows(
        owner,
        appendActive: () => active,
        append: {
          'author': owner,
          'kind': '时光日记',
          'body': '',
          'time': '2026-12-22T00:00:00',
          '_clip': view,
        },
      );
      if (mode == 'valid') {
        await result;
        break;
      }
      await expectLater(
        result,
        mode == 'oversize'
            ? throwsA(
                isA<PlatformException>().having((e) => e.code, 'code', 'size'),
              )
            : mode == 'space' || mode == 'interrupted'
            ? throwsA(isA<PlatformException>())
            : throwsStateError,
      );
      expect(await diaryRows(owner), isEmpty);
      expect(chunks(), 0);
    }
    final row = (await diaryRows(owner)).single;
    expect(() => sharedText(row), throwsStateError);
    final id = row['id'] as String;
    Future<void> trash(int version) async {
      await diaryRows(
        owner,
        trash: true,
        edit: (id: id, version: version, text: '', active: () => true),
      );
      expect(chunks(), 2);
      await expectLater(
        readClip(owner, id, () => true, (_) async {}),
        throwsStateError,
      );
    }

    await trash(0);
    await restoreDiary(
      owner,
      (await diaryRows(owner, includeTrash: true)).single,
      ok,
    );
    expect(chunks(), 2);
    await trash(2);
    await eraseTrash(owner, id, 'permanent', ok, diaryVersion: 3);
    expect(chunks(), 0);
  }, timeout: const Timeout(Duration(minutes: 2)));
}

class _Loopback extends HttpOverrides {}

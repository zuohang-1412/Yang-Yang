import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/backup_copy.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'package:yangyang/features/reminders.dart' show vault;

import 'accounts.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('50 MiB H.264 单包内存与双视频超限保护', (t) async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    c.listen(identityProvider, (_, _) {});
    final repo = c.read(identityProvider);
    const pair = String.fromEnvironment('BACKUP_MEMORY_PAIR');
    final marker = 'backup-memory-$pair';
    final cold = pair.isNotEmpty && await vault.read(key: marker) == 'ready';
    final owner = cold
        ? (await repo.diaryOwner())!
        : (await testAccount(
            repo,
            '139${DateTime.now().microsecondsSinceEpoch.toString().substring(8)}',
            '虚构容量',
          )).profile.yangyangId;
    Future<void> importMovie() async {
      final client = HttpClient();
      final req = await client.getUrl(
        Uri.parse('http://127.0.0.1:18744/sample.mp4'),
      );
      final res = await req.close();
      expect(res.contentLength, clipLimit);
      final chunks = StreamIterator(res);
      var more = true;
      final messenger = t.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(clipChannel, (call) async {
        if (call.method != 'readVideo') return null;
        final buf = BytesBuilder(copy: false);
        while (more && buf.length < 131072) {
          more = await chunks.moveNext();
          if (more) buf.add(chunks.current);
        }
        return buf.takeBytes();
      });
      try {
        final rows = await diaryRows(
          owner,
          appendActive: () => true,
          append: {
            'author': owner,
            'kind': '时光日记',
            'backup': true,
            'time': DateTime.now().toIso8601String(),
            'body': '虚构大视频',
            '_clip': (Uri url) async {},
          },
        );
        expect(rows.first['video'], res.headers.value('X-Video-Sha256'));
        expect(rows.first['videoBytes'], clipLimit);
      } finally {
        messenger.setMockMethodCallHandler(clipChannel, null);
        await chunks.cancel();
        client.close(force: true);
      }
    }

    int reads = 0;
    Future<BackupPlan> plan({bool both = false}) async => BackupPlan(
      owner,
      '个人',
      (await diaryRows(owner)).take(both ? 2 : 1).toList(),
      (row, emit) {
        reads++;
        return backupClip(owner, row, emit);
      },
    );
    if (!cold) {
      await importMovie();
      await importMovie();
      if (pair.isNotEmpty) {
        await vault.write(key: marker, value: 'ready');
        await Future<void>.delayed(const Duration(seconds: 1));
        debugPrint("BACKUP_FIXTURE_READY");
        return;
      }
    }
    final base = ProcessInfo.currentRss;
    int peak = base, puts = 0;
    void sample() {
      peak = max(peak, ProcessInfo.currentRss);
    }

    final timer = Timer.periodic(
      const Duration(milliseconds: 50),
      (_) => sample(),
    );
    addTearDown(timer.cancel);
    final source = await plan();
    final code = recoveryCode();
    await transferArchive(owner, '个人', code, source.length, source.write, (
      req,
    ) {
      sample();
      if (req.action == 'put') puts++;
      return repo.authenticated((a, t) => a.backupBlock(req, t));
    }, () async => (await plan()).stamp == source.stamp);
    timer.cancel();
    expect(reads, 1);
    expect(puts, archiveParts('个人', source.length));
    final before = (await repo.authenticated((a, t) => a.backupIndex(t)))
        .entries
        .single;
    debugPrint(
      'BACKUP_RSS base=$base peak=$peak delta=${peak - base} bytes=${source.length} blocks=$puts',
    );
    final start = ProcessInfo.currentRss;
    await expectLater(plan(both: true), throwsA(isA<ArchiveTooLarge>()));
    debugPrint(
      'BACKUP_REJECT base=$start delta=${ProcessInfo.currentRss - start} reads=$reads',
    );
    expect(reads, 1);
    final rows = await diaryRows(owner);
    expect(rows.length, 2);
    for (final row in rows) {
      await backupClip(owner, row, (_) async {});
    }
    final after = (await repo.authenticated((a, t) => a.backupIndex(t)))
        .entries
        .single;
    expect(after.archive, before.archive);
    expect(after.digest, before.digest);
    await verifyArchive(
      after,
      owner,
      code,
      (req) => repo.authenticated((a, t) => a.backupBlock(req, t)),
    );
    if (cold) await vault.delete(key: marker);
  }, timeout: const Timeout(Duration(minutes: 12)));
}

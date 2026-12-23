import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/backup_copy.dart';
import 'package:yangyang/features/backup_scope.dart';

void main() {
  test('照片和视频去向分别生效，混合记录不夹带未选原件', () {
    for (final photo in ['云', '自有设备', '仅本机', 'unknown']) {
      for (final video in ['云', '自有设备', '仅本机', 'unknown']) {
        final choices = {'照片': photo, '视频': video};
        expect(dailyMediaAllowed({'photo': 'a'}, choices), photo == '云');
        expect(dailyMediaAllowed({'videoBytes': 10}, choices), video == '云');
        expect(
          dailyMediaAllowed({'photoHash': 'a', 'video': 'b'}, choices),
          photo == '云' && video == '云',
        );
        expect(dailyMediaAllowed({'body': '文字'}, choices), true);
      }
    }
  });

  test('断线、跨小时清理部分块、回执丢失和冷启动只补缺块', () async {
    final dir = await Directory.systemTemp.createTemp();
    addTearDown(() => dir.delete(recursive: true));
    final code = recoveryCode();
    final blocks = <int, String>{};
    var commits = 0, ready = false, online = true;
    final puts = <int>[];
    final ids = <String>{};
    String? ticket;
    Future<CopyReceipt> send(CopyRequest r) async {
      ids.add(r.archive);
      if (!online) throw StateError('offline');
      switch (r.action) {
        case 'status':
          return CopyReceipt(
            data: List.generate(
              r.total,
              (i) => blocks.containsKey(i) ? '1' : '0',
            ).join(),
            created: 0,
            ready: ready,
          );
        case 'put':
          blocks[r.part] = r.data;
          puts.add(r.part);
          if (puts.length == 2) online = false;
        case 'commit':
          commits++;
          ready = true;
          throw StateError('receipt');
        case 'cancel':
          fail('cancelled');
      }
      return CopyReceipt(data: blocks[r.part] ?? '', created: 0, ready: ready);
    }

    final bytes = Uint8List(600000);
    Future<BackupInfo> run() => transferArchive(
      'a',
      '个人',
      code,
      bytes.length,
      (emit) => emit(bytes),
      send,
      () async => true,
      resume: ResumeFile(dir, ticket, (v) async {
        ticket = v;
      }),
    );
    await expectLater(run(), throwsStateError);
    online = true;
    blocks.remove(0);
    await expectLater(run(), throwsStateError);
    await run();
    await run();
    expect(await dir.list().isEmpty, true);
    expect(ids, hasLength(1));
    expect(puts, [0, 1, 0, 2]);
    expect(commits, 1);
  });
  test('服务清空、损坏缓存、拒绝状态查询及已完成回执分别处理', () async {
    final directory = await Directory.systemTemp.createTemp();
    addTearDown(() => directory.delete(recursive: true));
    String? ticket;
    final code = recoveryCode();
    final blocks = <int, String>{};
    var ready = false,
        reject = false,
        pause = true,
        commits = 0,
        cancels = 0,
        puts = 0;
    String? active;
    Future<CopyReceipt> send(CopyRequest request) async {
      switch (request.action) {
        case 'status':
          if (reject) throw StateError('denied');
          return CopyReceipt(
            data: List.generate(
              2,
              (i) => blocks.containsKey(i) ? '1' : '0',
            ).join(),
            created: 1,
            ready: ready,
          );
        case 'cancel':
          expect(ready, false);
          blocks.clear();
          active = null;
          cancels++;
        case 'put':
          active ??= request.archive;
          expect(request.archive, active);
          blocks[request.part] = request.data;
          puts++;
          if (pause) throw StateError('offline');
        case 'commit':
          expect(blocks, hasLength(2));
          commits++;
          ready = true;
      }
      return CopyReceipt(
        data: blocks[request.part] ?? '',
        created: 1,
        ready: ready,
      );
    }

    Future<BackupInfo> run() => transferArchive(
      'a',
      '个人',
      code,
      300000,
      (emit) => emit(Uint8List(300000)),
      send,
      () async => true,
      resume: ResumeFile(directory, ticket, (s) async {
        ticket = s;
      }),
    );
    await expectLater(run(), throwsStateError);
    final saved = ticket;
    await (await directory.list().single as File).writeAsString('damaged');
    reject = true;
    await expectLater(run(), throwsStateError);
    expect(ticket, saved);
    expect(puts, 1);
    expect(cancels, 0);
    reject = false;
    pause = false;
    final first = await run();
    expect(cancels, 1);
    expect(commits, 1);
    expect(puts, 3);
    expect((await run()).archive, first.archive);
    expect(puts, 3);
    ready = false;
    active = null;
    blocks.clear();
    expect((await run()).archive, isNot(first.archive));
    expect(commits, 2);
    expect(puts, 5);
  });
}

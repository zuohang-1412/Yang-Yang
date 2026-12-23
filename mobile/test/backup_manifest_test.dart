import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/backup_manifest.dart';
import 'package:yangyang/features/backup_copy.dart';

import '../integration_test/backup_sample.dart';

void main() {
  test('Dart 原始清单与独立 Python 读回交叉验证，漏项一律拒绝', () async {
    const photo =
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';
    final row = {'id': 'one', 'body': '虚构🍃', 'photo': photo};
    final other = {
      'id': 'two',
      'body': '测试',
      'temperature': 36.5,
      'shopping': {'虚构': true},
    };
    final raw = sampleVideo();
    final video = {
      'id': 'three',
      'body': '虚构视频',
      'videoBytes': raw.length,
      'video': sha256.convert(raw).toString(),
    };
    final inventory = SourceManifest()
      ..personal({...row, 'draft': '排除', 'apiKey': '排除'})
      ..personal(other)
      ..personal(video);
    const owner = 'simulated';
    Future<int> check(
      List<Map<String, dynamic>> rows,
      String scope,
      SourceManifest source, {
      bool wrong = false,
    }) async {
      final plan = BackupPlan(
        owner,
        scope,
        rows,
        (row, emit) => emit(ascii.encode(base64Encode(raw))),
      );
      final blocks = <String>[];
      final key = recoveryCode();
      final info = await transferArchive(
        owner,
        scope,
        key,
        plan.length,
        plan.write,
        (r) async {
          if (r.action == 'put') blocks.add(r.data);
          return CopyReceipt(
            data: r.action == 'get' ? blocks[r.part] : '',
            created: 0,
            ready: true,
          );
        },
        () async => true,
      );
      final python = File('../server/.venv/bin/python');
      final child = await Process.start(
        python.existsSync() ? python.absolute.path : 'python3',
        ['-m', 'tests.backup_interop'],
        workingDirectory: '../server',
      );
      child.stdin.write(
        jsonEncode({
          'info': info.toJson(),
          'blocks': blocks,
          'key': key,
          'reference': source.code(
            wrong ? 'other' : info.archive,
            owner,
            scope,
          ),
        }),
      );
      await child.stdin.close();
      return child.exitCode;
    }

    final full = [
      other,
      video,
      {...row, 'photoHash': sha256.convert(utf8.encode(photo)).toString()},
    ];
    expect(await check(full, '个人', inventory), 0);
    expect(await check([video, full.last], '个人', inventory), 3);
    expect(
      await check(
        [
          other,
          {'id': 'three', 'body': '虚构视频'},
          full.last,
        ],
        '个人',
        inventory,
      ),
      3,
    );
    expect(
      await check(
        [
          other,
          video,
          {'id': 'one', 'body': '虚构🍃'},
        ],
        '个人',
        inventory,
      ),
      3,
    );
    expect(await check(full, '个人', inventory, wrong: true), 3);
    final family = SourceManifest()..family('id', '家庭', 2);
    expect(
      await check(
        [
          {'id': 'id', 'body': '家庭', 'version': 2},
        ],
        'home',
        family,
      ),
      0,
    );
  });
}

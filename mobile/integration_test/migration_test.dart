import 'package:flutter/foundation.dart' show listEquals;

import 'dart:typed_data';

import 'package:yangyang/features/nas_store.dart';
import 'package:crypto/crypto.dart';

import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'accounts.dart';
import 'backup_sample.dart';

class _Link extends Transport {
  bool offline = false, untrusted = false;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) throw const ApiFailure('network');
    final data = await super.send(method, path, body: body, token: token);
    if (untrusted && path == '/v1/personal-archive') data['trusted'] = false;
    return data;
  }
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  if (Platform.isIOS) {
    // Let iOS deliver initial accessibility state before testWidgets records
    // the baseline number of semantics handles. Keep leak checks enabled.
    setUpAll(() async {
      final previous = binding.framePolicy;
      binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
      runApp(const SizedBox.shrink());
      await binding.waitUntilFirstFrameRasterized;
      await binding.endOfFrame;
      binding.framePolicy = previous;
    });
  }
  testWidgets('迁移中断、续传和切换后冷启', (t) async {
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = _Link();
    final api = ApiClient(link);
    final repo = IdentityRepository(api, vault);
    final c = ProviderContainer(
      overrides: [identityProvider.overrideWithValue(repo)],
    );
    addTearDown(c.dispose);
    addTearDown(link.close);
    Future<void> wait(String label) async {
      for (int i = 0; i < 120 && !t.any(find.text(label)); i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.text(label), findsWidgets, reason: label);
    }

    Future<void> hit(String label) async {
      await wait(label);
      final f = find.text(label).first;
      await Scrollable.ensureVisible(t.element(f), alignment: 0.45);
      await t.pumpAndSettle();
      debugPrint('STEP $label');
      await t.tap(f);
      await t.pumpAndSettle();
      for (var i = 0; i < 1200 && t.any(find.text('正在核对原件')); i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('正在核对原件'), findsNothing);
    }

    const marker = 'move.135';
    final phase = int.parse(await vault.read(key: marker) ?? "0");
    final cold = phase > 0;
    final base = DateTime.now().millisecondsSinceEpoch % 1000000;
    String phone(int i) =>
        '139${base.toString().padLeft(6, "0")}${Platform.isIOS ? 1 : 2}$i';
    if (!cold) await testAccount(repo, phone(1), '虚构雨滴');
    final owner = (await repo.diaryOwner())!;

    final movie = Uint8List.fromList([
      ...sampleVideo(),
      0,
      64,
      0,
      0,
      ..."free".codeUnits,
      ...List.generate(4194296, (i) => (i ~/ 1048576) + 1),
    ]);
    const photo =
        'iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAFElEQVR4nGOwIREwjGoY1TB8NQAAsy20AUtA9AgAAAAASUVORK5CYII=';
    if (!cold) {
      final messenger = t.binding.defaultBinaryMessenger;
      var pos = 0;
      messenger.setMockMethodCallHandler(clipChannel, (call) async {
        if (call.method != 'readVideo') return null;
        final start = pos;
        pos = (pos + 131072).clamp(0, movie.length);
        return movie.sublist(start, pos);
      });
      const photo =
          'iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAFElEQVR4nGOwIREwjGoY1TB8NQAAsy20AUtA9AgAAAAASUVORK5CYII=';
      try {
        for (final fields in <Map<String, dynamic>>[
          {'photo': photo, 'backup': true, 'revoked': true},
          {'photo': photo, 'backup': true},
          {'photo': photo, 'backup': true},
          {'_clip': (Uri url) async {}, 'backup': true},
        ]) {
          pos = 0;
          await diaryRows(
            owner,
            appendActive: () => true,
            append: {
              'author': owner,
              'kind': '时光日记',
              'time': '2026-01-01',
              'body': '虚构片段',
              'subject': '自己',
              ...fields,
            },
          );
        }
      } finally {
        messenger.setMockMethodCallHandler(clipChannel, null);
      }
    }

    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await t.pumpAndSettle();
    Future<void> icon(String name) async {
      final f = find.byTooltip(name);
      await Scrollable.ensureVisible(t.element(f.last));
      await t.pumpAndSettle();
      await t.tap(f.last);
      await t.pumpAndSettle();
    }

    await icon('提醒与免打扰');
    await icon('免费额度');
    await hit('核对同步和备份内容');
    if (!cold) {
      await hit('个人备份 · 私人日记');
      await hit('照片存到自有设备');
      await hit('视频存到自有设备');
    }
    if (phase != 3) {
      await hit('连接 NAS 与查看预览');
      await wait('本机预览 3 项 · 缺失或损坏 0 项');
    }
    final dir = Directory('${Directory.systemTemp.path}/yy135');
    if (!cold && dir.existsSync()) dir.deleteSync(recursive: true);
    dir.createSync(recursive: true);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 19135);
    addTearDown(() => server.close(force: true));
    var free = 0, puts = 0, duplicates = 0;
    bool corrupt = false;
    server.listen((r) async {
      final key = r.uri.path.substring(1);
      final f = File('${dir.path}/$key');
      if (r.method == 'PROPFIND') {
        await r.drain<void>();
        r.response.statusCode = 207;
        r.response.write(
          '<multistatus xmlns="DAV:"><response><propstat><prop><quota-available-bytes>$free</quota-available-bytes></prop><status>HTTP/1.1 200 OK</status></propstat></response></multistatus>',
        );
      } else if (r.method == 'PUT') {
        final bytes = await r.expand((e) => e).toList();
        if (f.existsSync()) duplicates++;
        puts++;
        if (phase == 0 && puts == 3) {
          r.response.statusCode = 507;
        } else {
          await f.writeAsBytes(bytes, flush: true);
          r.response.statusCode = 201;
        }
      } else if (f.existsSync()) {
        final bytes = await f.readAsBytes();
        if (corrupt && key.contains('-v-')) bytes[0] ^= 1;
        r.response.add(bytes);
      } else {
        r.response.statusCode = 404;
      }
      await r.response.close();
    });
    final store = NasStore(
      Uri.parse('http://127.0.0.1:19135/'),
      'fiction',
      'test',
    );
    Future<void> fill() async {
      for (final (i, v) in [
        store.folder.toString(),
        store.user,
        store.password,
      ].indexed) {
        await t.enterText(find.byType(TextField).at(i), v);
      }
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle();
    }

    if (phase != 3) await fill();
    final rows = (await diaryRows(owner))
        .where((r) => r['revoked'] == null && !r.containsKey('revoked'))
        .toList();
    expect(rows.length, 3);
    Future<void> read(bool moved) async {
      for (final row in rows) {
        final video = row['video'] != null;
        final bytes = await readPreferred(owner, row, video ? '视频' : '照片', (
          folder,
        ) async {
          expect(folder, store.folder.toString());
          return store;
        }, () async => await repo.diaryOwner() == owner);
        if (!moved) {
          expect(bytes, isNull);
          continue;
        }
        expect(listEquals(bytes, video ? movie : base64Decode(photo)), isTrue);
        if (video) {
          await viewRemoteClip(bytes!, () => true, (url) async {
            final client = HttpClient();
            try {
              final response = await (await client.getUrl(url)).close();
              expect(
                (await sha256.bind(response).single).toString(),
                row['video'],
              );
            } finally {
              client.close(force: true);
            }
          });
        }
      }
    }

    free = 50000000;
    if (phase == 0) {
      free = 0;
      await hit('预览迁移');
      expect(find.textContaining('空间不足'), findsOneWidget);
      expect(puts, 0);
      free = 50000000;
      await hit('预览迁移');
      await hit('一键迁移并核验');
      expect(
        puts,
        3,
        reason: t
            .widgetList<Text>(find.byType(Text))
            .map((w) => w.data)
            .where((v) => v != null && v.length < 90)
            .join('|'),
      );
      expect(dir.listSync().length, 2);
      await read(false);
    } else if (phase == 1) {
      await read(false);
      await hit('预览迁移');
      expect(find.textContaining('已核实断点 2 块'), findsOneWidget);
      await hit('一键迁移并核验');
      expect(find.textContaining('已切换 3 条引用'), findsOneWidget);
      expect(duplicates, 0);
      expect(puts, 4);
      await read(true);
    } else if (phase == 2) {
      await read(true);
      await hit('添加核验目录');
      const inspect = '检查多设备副本完整性';
      await hit(inspect);
      expect(find.textContaining('目录 1 · 核验一致 3/3'), findsOneWidget);
      corrupt = true;
      await hit(inspect);
      expect(find.textContaining('目录 1 · 核验一致 2/3'), findsOneWidget);
      await fill();
      await hit('预览清理影响');
      expect(find.text('确认清理本机来源'), findsNothing);
      corrupt = false;
      final rollback = <MoveEntry>[];
      for (final r in rows) {
        final original = (await originalFor(
          owner,
          r,
          r['video'] != null ? '视频' : '照片',
        ))!;
        rollback.add((row: r, ref: original.ref, preview: original.thumb));
      }
      await expectLater(
        commitMove(owner, rollback, 'rollback', () async => false, clean: true),
        throwsStateError,
      );
      await hit('预览清理影响');
      await hit('确认清理本机来源');
      await hit('取消');
      await read(true);
      await hit('确认清理本机来源');
      await hit('本人确认清理');
      await wait('已清理本机来源，保留 NAS 原件');
      expect(
        (await diaryRows(owner)).where((r) => r.containsKey('photo')).length,
        1,
      );
    } else {
      await read(true);
      final id = rows.last['id'];
      await diaryRows(
        owner,
        edit: (id: id as String, version: 0, text: '改文字', active: () => true),
      );
      await diaryRows(
        owner,
        edit: (id: id, version: 1, text: '改文字', active: () => true),
        trash: true,
      );
      await restoreDiary(
        owner,
        (await diaryRows(owner, recordId: id, includeTrash: true)).single,
        () async => true,
      );
      final restored = (await diaryRows(owner, recordId: id)).single;
      expect(
        listEquals(
          await readPreferred(
            owner,
            restored,
            '照片',
            (_) async => store,
            () async => true,
          ),
          base64Decode(photo),
        ),
        isTrue,
      );
      await hit('照片存到仅本机');
      await hit('视频存到仅本机');
      Navigator.of(t.element(find.text('照片存到仅本机'))).popUntil((r) => r.isFirst);
      await t.pumpAndSettle();
      await hit('时光');
      expect(find.byKey(const ValueKey('time')), findsOneWidget);
      Future<void> unlock(String kind) async {
        await wait('读取 NAS $kind');
        final fields = find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        );
        await t.enterText(fields.first, store.user);
        await t.enterText(fields.last, store.password);
        FocusManager.instance.primaryFocus?.unfocus();
        await t.pumpAndSettle();
        await hit('读取原件');
      }

      await hit('播放 NAS 视频');
      await unlock('视频');
      await hit('关闭');
      await hit('查看原图');
      await unlock('照片');
      await wait('放大');
      await hit('收起原图');
      await hit('首页');
      await icon('提醒与免打扰');
      await icon('免费额度');
      await hit('核对同步和备份内容');
      await hit('照片存到自有设备');
      await hit('视频存到自有设备');
      await hit('连接 NAS 与查看预览');
      await wait('本机预览 0 项 · 缺失或损坏 0 项');
      expect(find.textContaining('本机仅留缩略图'), findsNWidgets(2));
      await fill();
      await hit('添加核验目录');
      const inspect = '检查多设备副本完整性';
      link.untrusted = true;
      await hit(inspect);
      await wait('权限已变更或无法核对，请返回重试');
      await repo.signOut();
      await t.pumpAndSettle();
      await testAccount(repo, phone(2), '虚构雨滴');
      expect(await diaryRows((await repo.diaryOwner())!), isEmpty);
      dir.deleteSync(recursive: true);
    }
    await vault.write(key: marker, value: '${phase + 1}');
    debugPrint('MOVE135 OK phase=$phase puts=$puts duplicates=$duplicates');
  });
}

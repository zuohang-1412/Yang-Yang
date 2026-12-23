import 'package:crypto/crypto.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:yangyang/features/backup_copy.dart' show MissingOriginals;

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
import 'package:yangyang/features/reminders.dart' show buildBackup;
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
  testWidgets('分媒体 NAS 原件、撤权和冷启', (t) async {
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
      for (var i = 0; i < 200 && t.any(find.text('正在核对原件')); i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('正在核对原件'), findsNothing);
    }

    const marker = 'nas.cold.134';
    final cold = await vault.read(key: marker) != null;
    final base = DateTime.now().millisecondsSinceEpoch % 1000000;
    String phone(int i) =>
        '139${base.toString().padLeft(6, "0")}${Platform.isIOS ? 1 : 2}$i';
    if (!cold) await testAccount(repo, phone(1), '虚构雨滴');
    final owner = (await repo.diaryOwner())!;

    final movie = sampleVideo();
    if (!cold) {
      final messenger = t.binding.defaultBinaryMessenger;
      var pos = 0;
      messenger.setMockMethodCallHandler(clipChannel, (call) async {
        if (call.method != 'readVideo') return null;
        final start = pos;
        pos = (pos + 132072).clamp(0, movie.length);
        return movie.sublist(start, pos);
      });
      const photo =
          'iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAFElEQVR4nGOwIREwjGoY1TB8NQAAsy20AUtA9AgAAAAASUVORK5CYII=';
      try {
        for (final fields in <Map<String, dynamic>>[
          {'photo': photo, 'backup': true},
          {'photo': photo, 'backup': true},
          {'photo': photo, 'backup': true, 'revoked': true},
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
    await hit('连接 NAS 与查看预览');
    await wait('本机预览 3 项 · 缺失或损坏 0 项');
    final files = <String, List<int>>{};
    var server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    int calls = 0, writes = 0;
    final port = server.port;
    void listen() => server.listen((r) async {
      calls++;
      final key = r.uri.path;
      if (r.method == 'PUT') {
        writes++;
        files[key] = await r.expand((e) => e).toList();
        r.response.statusCode = 201;
      } else if (files.containsKey(key)) {
        r.response.add(files[key]!);
      } else {
        r.response.statusCode = 404;
      }
      await r.response.close();
    });
    listen();
    final fields = find.byType(TextField);
    for (final (i, value) in [
      'http://127.0.0.1:${server.port}/',
      'sample',
      'fiction',
    ].indexed) {
      await t.enterText(fields.at(i), value);
    }
    FocusManager.instance.primaryFocus?.unfocus();
    await t.pumpAndSettle();
    final rows = await diaryRows(owner);
    final photoBytes = base64Decode(
      rows.firstWhere((r) => r['photo'] != null)['photo'],
    );
    for (final kind in ['照片', '视频']) {
      final button =
          find.textContaining('复制并核验 $kind').evaluate().first.widget as Text;
      await hit(button.data!);
      expect(find.textContaining('NAS 原件读回一致'), findsOneWidget);
      expect(
        files.values.last,
        orderedEquals(kind == '照片' ? photoBytes : movie),
      );
    }
    final read =
        (find.textContaining('读回核验 照片').evaluate().first.widget as Text).data!;
    await server.close(force: true);
    await hit(read);
    expect(find.textContaining('原件暂不可用'), findsOneWidget);
    expect(find.textContaining('本机缩略图'), findsNWidgets(3));
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    listen();
    final key = files.keys.first;
    files.remove(key);
    final prior = calls;
    await hit(read);
    expect(find.textContaining('原件暂不可用'), findsOneWidget);
    files[key] = [...photoBytes]..[0] ^= 1;
    await hit(read);
    expect(find.textContaining('原件暂不可用'), findsOneWidget);
    files[key] = photoBytes;
    await hit(read);
    expect(calls, prior + 3);
    expect(find.textContaining('读回一致'), findsOneWidget);
    final board = await repo.authenticated((a, t) => a.lifeBoard(t));
    for (final kind in ['照片', '视频']) {
      await expectLater(
        buildBackup(owner, '个人', null, board, {kind: '自有设备'}, () async => true),
        throwsA(isA<MissingOriginals>()),
      );
    }
    for (final automatic in [true, false]) {
      for (final video in [true, false]) {
        final result = await buildBackup(
          owner,
          '个人',
          null,
          board,
          {'照片': video ? '自有设备' : '云', '视频': video ? '云' : '自有设备'},
          () async => true,
          automatic: automatic,
        );
        final out = <int>[];
        await result.plan.write((b) async {
          out.addAll(b);
        });
        final body = utf8.decode(out);
        expect(body.contains(base64Encode(photoBytes)), !video);
        expect(body.contains(base64Encode(movie)), video);
      }
    }

    // Only mutate the synthetic fixture after all backup-plan assertions.
    if (cold) {
      Navigator.of(t.element(find.text('检查多设备副本完整性'))).pop();
      await t.pumpAndSettle();
      final directory = await const MethodChannel('yangyang/epoch')
          .invokeMethod<String>('diaryDirectory');
      final name = 'diary-development-${sha256.convert(utf8.encode(owner))}';
      final secret = await vault.read(key: name);
      final db = sqlite3.open('$directory/$name.db', mode: OpenMode.readWrite);
      try {
        db.execute("PRAGMA key = '$secret'");
        final photos = rows
            .where(
              (r) =>
                  r['body'] == '虚构片段' &&
                  r['photo'] != null &&
                  r['revoked'] == null,
            )
            .toList();
        expect(photos, hasLength(2));
        for (final (i, row) in photos.indexed) {
          final data = Map.of(row)
            ..remove('id')
            ..remove('photo');
          if (i == 1) data['photo'] = '!';
          db.execute('UPDATE diary SET payload=? WHERE author=? AND id=?', [
            jsonEncode(data),
            owner,
            row['id'],
          ]);
        }
      } finally {
        db.close();
      }
      await diaryRows(
        owner,
        appendActive: () => true,
        append: {
          'author': owner,
          'kind': '时光日记',
          'time': '2026-01-01',
          'body': '无核验依据',
          'photo': '!',
          'backup': true,
        },
      );
      await hit('连接 NAS 与查看预览');
      await wait('本机预览 1 项 · 缺失或损坏 3 项');
    }
    final second = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => second.close(force: true));
    expect(writes, 2);
    writes = 0;
    second.listen((r) async {
      if (r.method != 'GET') writes++;
      if (r.uri.path == key) {
        r.response.statusCode = 404;
      } else {
        r.response.add([...movie]..[0] ^= 1);
      }
      await r.response.close();
    });
    for (final target in [port, port, second.port]) {
      for (final (i, v) in [
        'http://127.0.0.1:$target/',
        'sample',
        'fiction',
      ].indexed) {
        await t.enterText(fields.at(i), v);
      }
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle();
      await hit('添加核验目录');
    }
    expect(find.text('已选 2 个目录'), findsOneWidget);
    const inspect = '检查多设备副本完整性';
    final before = calls;
    await hit(inspect);
    expect(calls, before + 2);
    expect(
      find.textContaining(
        '目录 1 · 核验一致 3/${cold ? 4 : 3} 条引用 · 2 个文件 · ${photoBytes.length + movie.length} 字节',
      ),
      findsOneWidget,
    );
    expect(
      find.textContaining('目录 2 · 核验一致 0/${cold ? 4 : 3}'),
      findsOneWidget,
    );
    for (final word in [
      '缺件',
      '损坏',
      if (cold) '保护唯一核验通过的原件',
      if (cold) '应有 未知 字节',
    ]) {
      expect(find.textContaining(word), findsWidgets);
    }
    await server.close(force: true);
    await hit(inspect);
    expect(find.textContaining('离线'), findsOneWidget);
    if (cold) {
      expect(find.textContaining('无已核验来源'), findsOneWidget);
      expect(find.textContaining('保护唯一核验通过的原件'), findsOneWidget);
      expect(find.textContaining('仅从 目录 1'), findsNothing);
    }
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    listen();
    await hit(inspect);
    expect(
      find.textContaining(
        '目录 1 · 核验一致 3/${cold ? 4 : 3} 条引用 · 2 个文件 · ${photoBytes.length + movie.length} 字节',
      ),
      findsOneWidget,
    );
    expect(writes, 0);
    expect(files[key], orderedEquals(photoBytes));
    if (cold) {
      link.untrusted = true;
    } else {
      await vault.write(
        key: '${IdentityRepository.sessionKey}.scope.$owner.照片',
        value: '仅本机',
      );
    }
    final prev = calls;
    await hit(inspect);
    link.untrusted = false;
    expect(calls, prev);
    expect(find.textContaining('权限已变更'), findsOneWidget);
    await vault.write(
      key: '${IdentityRepository.sessionKey}.scope.$owner.照片',
      value: '自有设备',
    );
    if (cold) {
      await repo.signOut();
      await t.pumpAndSettle();
      await testAccount(repo, phone(2), '虚构雨滴');
      await t.pumpAndSettle();
      expect(find.textContaining('本机缩略图', skipOffstage: false), findsNothing);
      expect(await diaryRows((await repo.diaryOwner())!), isEmpty);
      await vault.delete(key: marker);
    } else {
      await vault.write(key: marker, value: 'yes');
    }
    debugPrint('NAS134 OK cold=$cold');
  });
}

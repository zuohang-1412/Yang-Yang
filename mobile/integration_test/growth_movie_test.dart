import 'package:crypto/crypto.dart';

import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart';
import 'package:yangyang/features/growth_movie.dart';
import 'package:yangyang/api/client.g.dart' hide Archive;
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:yangyang/features/identity/data/identity_repository.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('成长 MV 本机播放、撤回与冷启', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = Transport();
    addTearDown(link.close);
    final c = ProviderContainer(
      overrides: [
        identityProvider.overrideWithValue(
          IdentityRepository(ApiClient(link), vault),
        ),
      ],
    );
    addTearDown(c.dispose);
    final repo = c.read(identityProvider);
    Future<void> tap(Finder f, String label) async {
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
      await t.pump(const Duration(milliseconds: 400));

      for (var i = 0; i < 60 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(f, findsWidgets, reason: label);
      await Scrollable.ensureVisible(t.element(f.last), alignment: 0.5);
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
      await t.tap(f.last);
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
    }

    Future<void> hit(String label) => tap(find.text(label), label);
    Future<void> see(String text) async {
      for (
        var i = 0;
        i < 900 && find.textContaining(text).evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.textContaining(text), findsWidgets, reason: text);
    }

    const restore = bool.fromEnvironment('READ_BACK');
    const phone = String.fromEnvironment('PHONE');
    const pass = String.fromEnvironment('FIXTURE_PASSWORD');
    expect(Uri.parse(Transport.origin).host, '127.0.0.1');
    expect(const bool.fromEnvironment('ISOLATED_HEALTH_SIMULATOR'), isTrue);
    if (restore) {
      expect(await repo.restore(), isNotNull);
    } else {
      await repo.login(phone, pass);
      final board = await repo.authenticated((api, t) => api.deviceBoard(t));
      if (!board.here.trusted) {
        expect(board.canRecover, isTrue);
        final trusted = await repo.authenticated(
          (api, t) => api.approveDevice(
            DeviceApproval(
              password: pass,
              recover: true,
              code: board.here.code,
            ),
            t,
          ),
        );
        expect(trusted.trusted, isTrue);
      }
    }

    final data = await link.send('GET', '/fixture/${phone.substring(7)}');
    final home = (await repo.authenticated((a, t) => a.localFamilies(t)))
        .items
        .single;
    final rows = (data['rows'] as List).cast<Map<String, dynamic>>();
    final owner = rows.first['author'] as String;
    final dir = await getTemporaryDirectory();
    final file = File('${dir.path}/Growth.mp4');
    const native = bool.fromEnvironment('NATIVE_DIRECTORY');
    var revoke = false;
    await t.pumpWidget(
      MaterialApp(
        home: GrowthMovie(
          owner: owner,
          home: home,
          rows: rows,
          repo: repo,
          pick: () async =>
              XFile.fromData(base64Decode(data['audio']), name: 'pulse.m4a'),
          destination: native
              ? null
              : (method, args) async {
                  if (method == 'pickStories') {
                    if (revoke) {
                      final row = rows.first;
                      final frame = MovieFrame(
                        family: home.familyId,
                        member: home.member,
                        record: row['id'],
                        digest: sha256
                            .convert(base64Decode(row['photo']))
                            .toString(),
                      );
                      final state = await repo.authenticated(
                        (a, t) => a.movieFrame(frame, t),
                      );
                      await repo.authenticated(
                        (a, t) => a.movieFrame(
                          MovieFrame.fromJson({
                            ...frame.toJson(),
                            'revision': state.revision,
                            'subject': state.subjects.first.key,
                          }),
                          t,
                        ),
                      );
                    }
                    return true;
                  }
                  if (method == 'writeStory') {
                    final item = args as Map;
                    if (item['name'] != 'Growth.mp4') throw StateError('name');
                    await file.writeAsBytes(item['bytes']);
                  }
                  if (method == 'finishStories' &&
                      args == false &&
                      await file.exists()) {
                    await file.delete();
                  }
                  return null;
                },
        ),
      ),
    );
    if (!restore && !const bool.fromEnvironment('RETRY')) {
      for (final row in rows) {
        await tap(find.byKey(ValueKey('frame-${row['id']}')), '照片');
      }
      for (var i = 0; i < 6; i++) {
        await hit('允许导出');
      }
    } else {
      await see('第 3 张');
    }
    await hit(
      restore || const bool.fromEnvironment('RETRY') ? '重新选择草稿音乐' : '选择本机音乐',
    );
    await hit('我拥有这段音乐或已获配乐及导出授权');
    await hit('本机预览');
    await see('重播');
    final player = t.widget<VideoPlayer>(find.byType(VideoPlayer)).controller;
    await t.pump(const Duration(milliseconds: 800));
    expect((await player.position)!.inMilliseconds, greaterThan(0));
    expect(player.value.duration.inMilliseconds, closeTo(9000, 100));
    if (restore) {
      await hit('取消制作');
      await see('已取消');
      expect(find.byType(VideoPlayer), findsNothing);
      final previews = Directory('${dir.path}/growth-preview');
      expect(await previews.list().isEmpty, isTrue);
      await hit('本机预览');
      await see('重播');
    }
    await hit('已核对三张原片、全部人物及音乐许可。成片不含定位和照护备注。');
    revoke = restore && !native;
    if (restore && await file.exists()) await file.delete();
    await hit('另存 MP4');
    await see(revoke ? '请重新核对' : '已另存 Growth');
    if (!native) expect(await file.exists(), !restore);
    IdentityRepository.sessionRevision.value++;
    await see('账号已变化');
  });
}

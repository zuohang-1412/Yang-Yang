import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:video_player/video_player.dart';
import 'package:flutter/services.dart';

import 'accounts.dart';
import 'backup_sample.dart';

import 'package:yangyang/features/diary.dart' show videoCover;

import 'package:uuid/uuid.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Link extends Transport {
  bool offline = false;
  String? fault;
  Future<void> Function()? revoke;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) throw const ApiFailure('network');
    final result = await super.send(method, path, body: body, token: token);
    if (path.endsWith('/videos/read') && body?['part'] == 1 && fault != null) {
      final f = fault;
      fault = null;
      if (f == 'revoke') {
        await revoke!();
        return result;
      }
      if (f == 'interrupt') throw const ApiFailure('network');
      result['digest'] = 'broken';
    }
    return result;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('从首页进入时光核对视频同步', (t) async {
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = _Link();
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
    Future<void> hit(String label) async {
      final f = find.text(label);
      for (var i = 0; i < 60 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(f, findsWidgets, reason: label);
      await Scrollable.ensureVisible(t.element(f.last), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(f.last);
      await t.pumpAndSettle();
    }

    const cold = bool.fromEnvironment('VIDEO_COLD');
    const marker = 'test.video118';
    if (cold && await vault.read(key: marker) != null) {
      link.offline = true;
      await t.pumpWidget(
        UncontrolledProviderScope(container: c, child: const YangYangApp()),
      );
      await t.pumpAndSettle();
      await hit('私人日记');
      await hit('时光');
      expect(find.textContaining('虚构故事115'), findsWidgets);
      await t.tap(find.byTooltip('更多时光选项'));
      await t.pumpAndSettle();
      await hit('同步视频');
      await t.pumpAndSettle();
      for (int i = 0; i < 80 && find.text('播放同步原片').evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('播放同步原片'), findsOneWidget);
      expect(find.textContaining('权限可能变化'), findsOneWidget);
      await hit('播放同步原片');
      for (int i = 0; i < 150 && find.text('播放').evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      await t.pumpAndSettle();
      await t.tap(find.text('播放'));
      final colors = <int>[];
      for (var i = 0; i < 2; i++) {
        await t.pump(const Duration(milliseconds: 850));
        final boundary = t
            .element(find.byType(VideoPlayer))
            .findAncestorRenderObjectOfType<RenderRepaintBoundary>()!;
        final image = await boundary.toImage();
        final data = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        var red = 0;
        for (int j = 0; j < data.lengthInBytes; j += 4) {
          red += data.getUint8(j);
        }
        colors.add(red);
        image.dispose();
      }
      debugPrint('COLD118 frames $colors');
      expect(colors.last, greaterThan(colors.first));
      await t.tap(find.text('暂停'));
      await t.pumpAndSettle();
      await hit('关闭');
      await vault.delete(key: marker);
      debugPrint('COLD118 OK');
      return;
    }
    final suffix = DateTime.now().microsecondsSinceEpoch.toString().substring(
      9,
    );
    final phone = '139${suffix}1';
    final owner = (await testAccount(repo, phone, '虚构禾')).profile.yangyangId;
    final api = ApiClient(Transport());
    final author = await testSession(api, '139${suffix}2', '虚构小雨');
    if ((await api.myFamilies(author.token)).items.isEmpty) {
      final invitation = await api.invitePartner(
        PartnerRequest(
          yangyangId: owner,
          requestId: const Uuid().v4(),
          intent: 'new_family',
        ),
        author.token,
      );
      await repo.authenticated(
        (a, t) => a.acceptPartner(
          InvitationAction(invitationId: invitation.invitationId),
          t,
        ),
      );
    }
    final h = await repo.authenticated(
      (a, t) async => (await a.localFamilies(t)).items.single,
    );
    final peer = (await api.localFamilies(author.token)).items.single;
    final scope = PhotoScope(family: h.familyId, member: peer.member);
    final devices = await api.videoBoard(scope, author.token);
    final receiver = devices.devices.singleWhere((d) => d.member == h.member);
    final id = (await repo.diaryOwner())!;
    final raw = cold
        ? Uint8List.fromList([
            ...base64Decode(
              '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',
            ),
            0,
            4,
            0,
            8,
            102,
            114,
            101,
            101,
            ...Uint8List(262144),
          ])
        : sampleVideo();
    var offset = 0;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(clipChannel, (
      call,
    ) async {
      if (call.method != 'readVideo') return null;
      final end = (offset + 131072).clamp(0, raw.length);
      final bytes = raw.sublist(offset, end);
      offset = end;
      return bytes;
    });
    final row = <String, dynamic>{
      'author': id,
      'journalFamily': h.familyId,
      'kind': '时光日记',
      'subject': '自己',
      'body': '虚构故事115',
      'time': DateTime.now().toIso8601String(),
      '_clip': (Uri url) async {},
    };
    final rows = await diaryRows(id, appendActive: () => true, append: row);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      clipChannel,
      null,
    );
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await t.pumpAndSettle();
    await hit('时光');
    await hit('选择视频同步权限');
    await hit('${h.name} · ${h.familyId.substring(0, 8)}');
    await hit('仅发预览');
    await hit('确认发送');
    expect(find.textContaining('仅预览'), findsWidgets);
    await hit('撤回视频');
    await hit('允许原片');
    await hit('确认发送');
    await hit('撤回视频');
    var asset = const Uuid().v4();
    final digest = sha256.convert(raw).toString();
    Future<void> change(String access, int version) async {
      Uint8List? cover;
      if (version == 0 && access == 'preview') {
        await readClip(id, rows.single['id'], () => true, (url) async {
          cover = await videoCover(url);
        });
        expect(cover!.take(2), [255, 216]);
        expect(cover!.length, lessThan(raw.length));
      }
      Future<void> send(Uri? url) => uploadVideo(
        author.token,
        PhotoChange(
          family: h.familyId,
          member: peer.member,
          recipient: h.member,
          target: receiver.target,
          asset: asset,
          version: version,
          access: access,
          data: '',
          digest: cover == null ? digest : sha256.convert(cover!).toString(),
        ).toJson(),
        url,
        cover: cover,
      );
      if (version == 0 && cover == null) {
        await readClip(id, rows.single['id'], () => true, send);
      } else {
        await send(null);
      }
    }

    Future<void> waitFor(String label) async {
      for (int i = 0; i < 80 && find.text(label).evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.text(label), findsOneWidget);
    }

    await change('preview', 0);
    await hit('联网核对 / 重试');
    await hit('查看预览');
    await waitFor('仅缓存预览');
    expect(find.text('下载原片 / 重试'), findsNothing);
    final preview = (await api.videoBoard(
      scope,
      author.token,
    )).items.singleWhere((i) => i.asset == asset);
    await uploadVideo(
      author.token,
      PhotoChange(
        family: h.familyId,
        member: peer.member,
        recipient: h.member,
        target: receiver.target,
        asset: asset,
        version: 1,
        access: 'revoked',
        data: '',
        digest: preview.digest,
      ).toJson(),
      null,
    );
    asset = const Uuid().v4();
    await change('original', 0);
    await hit('联网核对 / 重试');
    await hit('查看预览');

    await waitFor('仅缓存预览');
    final key = await repo.authenticated(
      (a, t) async =>
          '${IdentityRepository.photoPrefix(t)}.video.${h.familyId}.${h.member}',
    );
    link.revoke = () => change('revoked', 1);
    link.fault = 'revoke';
    await hit('下载原片 / 重试');
    await waitFor('设备、身份或授权失效，请重新核对');
    expect(await syncedBlockCount(key), 0);
    asset = const Uuid().v4();
    await change('original', 0);
    await hit('联网核对 / 重试');
    for (final f in ['interrupt', 'corrupt']) {
      link.fault = f;
      await hit('下载原片 / 重试');
      await waitFor(f == 'interrupt' ? '网络中断，请重试' : '校验或保存失败，请重试');
      expect(find.text('播放同步原片'), findsNothing);
      expect(await syncedBlockCount(key), 0);
      await hit('联网核对 / 重试');
    }
    await hit('下载原片 / 重试');
    await waitFor('播放同步原片');
    expect(await syncedBlockCount(key), 3);
    if (const bool.fromEnvironment('ALBUM_HISTORY')) {
      await api.managePartnership(
        PartnershipAction(
          familyId: h.familyId,
          action: 'end',
          rosterVersion: 1,
        ),
        author.token,
      );
      final old = asset;
      asset = const Uuid().v4();
      await expectLater(change('original', 0), throwsA(isA<ApiFailure>()));
      asset = old;
      await hit('联网核对 / 重试');
      await waitFor('播放同步原片');
      debugPrint('VIDEO126 retained');
    }
    if (cold) {
      await vault.write(key: marker, value: 'ready');
      debugPrint('COLD118 READY');
      return;
    }
    link.offline = true;
    final cache = jsonDecode((await vault.read(key: key))!);
    cache['time'] = DateTime.now()
        .toUtc()
        .subtract(const Duration(hours: 24) - const Duration(seconds: 5))
        .toIso8601String();
    await vault.write(key: key, value: jsonEncode(cache));
    await hit('联网核对 / 重试');
    await hit('播放同步原片');
    await waitFor('播放');
    await t.tap(find.text('播放'));
    await waitFor('离线授权已到期，请联网核对');
    expect(find.byType(VideoPlayer), findsNothing);
    expect(await syncedBlockCount(key), 0);
    link.offline = false;
    await hit('联网核对 / 重试');
    await hit('下载原片 / 重试');
    await hit('播放同步原片');
    await waitFor('播放');
    await t.tap(find.text('播放'));
    await t.pump(const Duration(milliseconds: 250));
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await t.pumpAndSettle();
    expect(find.byType(VideoPlayer), findsNothing);
    if (const bool.fromEnvironment('ALBUM_HISTORY')) {
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await waitFor('播放同步原片');
      await hit('播放同步原片');
      await waitFor('播放');
      final player = t.widget<VideoPlayer>(find.byType(VideoPlayer)).controller;
      await t.tap(find.text('播放'));
      for (var i = 0; i < 30 && player.value.position == Duration.zero; i++) {
        await t.pump(const Duration(milliseconds: 50));
      }
      expect(player.value.isPlaying, isTrue);
      expect(player.value.position, greaterThan(Duration.zero));
      await change('preview', 1);
      debugPrint('VIDEO126 downgraded during playback');
    } else {
      await change('preview', 1);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    }
    await t.pump();
    await waitFor('查看预览');
    expect(find.text('播放同步原片'), findsNothing);
    expect(find.byType(VideoPlayer), findsNothing);
    expect(await syncedBlockCount(key), 0);
    await change('revoked', 2);
    await hit('联网核对 / 重试');
    expect(find.text('查看预览'), findsNothing);
  });
}

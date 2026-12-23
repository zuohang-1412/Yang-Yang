import 'accounts.dart';

import 'dart:ui' as ui;

import 'package:uuid/uuid.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Link extends Transport {
  final sent = <Map<String, dynamic>>[];
  bool offline = false;
  String? fault, uploaded;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) throw const ApiFailure('network');
    if (path.endsWith('/photos/change') && body?['version'] == 0) {
      uploaded = body!['data'];
    }
    final result = await super.send(method, path, body: body, token: token);
    if (path.endsWith('/photos/change') && body?['version'] == 0) {
      sent.add(body!);
      if (sent.length == 2) throw const ApiFailure('network');
    }
    if (path.endsWith('/photos/read') && fault != null) {
      final f = fault;
      fault = null;
      if (f == 'interrupt') throw const ApiFailure('network');
      result['digest'] = 'broken';
    }
    return result;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  for (final switchUser in [false, true]) {
    testWidgets(switchUser ? '核对旧合影时换号' : '从首页进入时光主动分享旧合影', (t) async {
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
      final devices = await api.photoBoard(scope, author.token);
      final id = (await repo.diaryOwner())!;
      final photos = <String>[];
      for (var i = 0; i < 4; i++) {
        final recorder = ui.PictureRecorder();
        ui.Canvas(recorder)
            .drawColor(ui.Color(0xff334455 + i), ui.BlendMode.src);
        final image = await recorder.endRecording().toImage(12, 12);
        final png = base64Encode(
          (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer
              .asUint8List(),
        );
        image.dispose();
        photos.add(png);
        await diaryRows(
          id,
          appendActive: () => true,
          append: {
            'author': id,
            'journalFamily': h.familyId,
            'kind': '时光日记',
            'subject': '自己',
            'body': '虚构秘密$i',
            'time': DateTime.now()
                .subtract(Duration(days: i + 1))
                .toIso8601String(),
            'photo': png,
          },
        );
      }
      expect(devices.items, isEmpty);
      await t.pumpWidget(
        UncontrolledProviderScope(container: c, child: const YangYangApp()),
      );
      await t.pumpAndSettle();
      await hit('私人日记');

      await hit('切换家庭');
      await hit('${h.name} · ${h.familyId.substring(0, 8)}');
      await hit('时光');
      for (final row in (await diaryRows(
        id,
      )).where((r) => photos.take(3).contains(r['photo']))) {
        final target = find.byKey(ValueKey('share-${row['id']}'));
        await t.scrollUntilVisible(
          target,
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await Scrollable.ensureVisible(t.element(target), alignment: 0.5);
        await t.pumpAndSettle();
        await t.tap(target);
        await t.pumpAndSettle();
      }
      await hit('主动分享旧记录（3 张）');
      if (switchUser) {
        await hit('允许原图');
        await hit('下一张');
        await repo.signOut();
        await testAccount(repo, '139${suffix}3', '虚构新号');
        await t.pumpAndSettle();
        expect(find.text('下一张'), findsNothing);
        expect(find.text('核对合影 2/3'), findsNothing);
        expect(link.sent, isEmpty);
        return;
      }
      await hit('允许原图');
      await hit('下一张');
      await hit('取消');
      await hit('仅发预览');
      final binding = WidgetsBinding.instance;
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await t.pumpAndSettle();
      expect(find.text('下一张'), findsNothing);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpAndSettle();
      expect(link.sent, isEmpty);
      for (var retry = 0; retry < 2; retry++) {
        await hit('允许原图');
        await hit('下一张');
        await hit('下一张');
        await hit('确认发送');
        if (retry == 0) {
          await hit('发送未完成，请联网核对后按原权限重试');
          expect(link.sent, hasLength(2));
          await hit('联网核对 / 重试');
        }
      }
      await hit('已核对 3 张合影的发送回执');
      expect(link.sent.map((b) => b['data']), unorderedEquals(photos.take(3)));
      expect(jsonEncode(link.sent), isNot(contains('虚构秘密')));
      final received = (await api.photoBoard(scope, author.token)).items;
      expect(received, hasLength(3));
      final files = <String>[];
      for (final i in received) {
        expect(i.recipient, peer.member);
        expect(i.target, devices.here);
        final file = await api.readPhotoFile(
          PhotoRead(
            family: h.familyId,
            member: peer.member,
            asset: i.asset,
            version: i.version,
            kind: 'original',
          ),
          author.token,
        );
        files.add(file.data);
      }
      expect(files, unorderedEquals(photos.take(3)));
      await hit('撤回照片');
      expect((await api.photoBoard(scope, author.token)).items, hasLength(2));
      await hit('仅发预览');
      await hit('下一张');
      await hit('下一张');
      await hit('确认发送');
      await hit('已核对 3 张合影的发送回执');
      final previews = (await api.photoBoard(
        scope,
        author.token,
      )).items.where((i) => i.access == 'preview');
      expect(previews, hasLength(3));
      expect(link.sent, hasLength(6));
      for (final item in previews) {
        final request = link.sent.singleWhere((b) => b['asset'] == item.asset);
        expect(request['access'], 'preview');
        expect(photos, isNot(contains(request['data'])));
        PhotoRead read(String kind) => PhotoRead(
          family: h.familyId,
          member: peer.member,
          asset: item.asset,
          version: item.version,
          kind: kind,
        );
        expect(
          (await api.readPhotoFile(read('preview'), author.token)).data,
          isNotEmpty,
        );
        await expectLater(
          api.readPhotoFile(read('original'), author.token),
          throwsA(
            isA<ApiFailure>().having((e) => e.code, 'code', 'unavailable'),
          ),
        );
      }
      await hit('仅发预览');
      await hit('下一张');
      await hit('下一张');
      if (const bool.fromEnvironment('ALBUM_HISTORY')) {
        await api.managePartnership(
          PartnershipAction(
            familyId: h.familyId,
            action: 'end',
            rosterVersion: 1,
          ),
          author.token,
        );
        await hit('确认发送');
        await hit('联网核对 / 重试');
        expect(find.text('仅发预览'), findsNothing);
        final after = (await api.photoBoard(scope, author.token)).items;
        expect(after.length, 5);
        for (final item in after) {
          final file = await api.readPhotoFile(
            PhotoRead(
              family: h.familyId,
              member: peer.member,
              asset: item.asset,
              version: item.version,
              kind: item.access,
            ),
            author.token,
          );
          if (item.access == 'original') expect(photos, contains(file.data));
        }
        debugPrint('OLD126 retained');
        return;
      }
      final old = (await diaryRows(id))
          .firstWhere((r) => r['photo'] == photos.first);
      await diaryRows(
        id,
        trash: true,
        edit: (
          id: old['id'] as String,
          version: (old['version'] ?? 0) as int,
          text: '',
          active: () => true,
        ),
      );
      await hit('确认发送');
      await hit('记录或身份已变化，请返回重新选择并预览');
      expect(link.sent, hasLength(6));
    });
  }
}

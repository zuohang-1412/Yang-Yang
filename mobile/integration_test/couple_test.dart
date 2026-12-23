import 'dart:io';
import 'dart:ui' as ui;
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'accounts.dart';

import 'package:uuid/uuid.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Loss extends Transport {
  String? saved, returned;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    final result = await super.send(method, path, body: body, token: token);
    if (path.endsWith('/couple/change') && body?['version'] == 0) {
      if (saved == null) {
        saved = result['asset'];
        if (Platform.isAndroid) {
          await Future<void>.delayed(const Duration(seconds: 4));
        }
        throw const ApiFailure('network');
      }
      returned = result['asset'];
    }
    return result;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('双端互访伴侣合影', (t) async {
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = _Loss();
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
      if (label == '分享为伴侣合影' && f.evaluate().isEmpty) {
        await t.scrollUntilVisible(
          f,
          300,
          scrollable: find
              .descendant(
                of: find.byType(ListView),
                matching: find.byType(Scrollable),
              )
              .first,
        );
      }
      for (var i = 0; i < 60 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(f, findsWidgets, reason: label);
      await Scrollable.ensureVisible(t.element(f.last), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(f.last);
      await t.pumpAndSettle();
    }

    final android = Platform.isAndroid;
    Future<void> wait(String label, {int ticks = 150}) async {
      for (var i = 0; i < ticks && find.text(label).evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.text(label), findsWidgets, reason: label);
    }

    Future<void> start() async {
      await t.pumpWidget(
        UncontrolledProviderScope(container: c, child: const YangYangApp()),
      );
      await t.pumpAndSettle();
    }

    const run = String.fromEnvironment('PAIR_RUN', defaultValue: '1256');
    const marker = 'couple125.$run';
    if (await vault.read(key: marker) != null) {
      final rows = await diaryRows((await repo.diaryOwner())!);
      expect(
        rows.singleWhere((r) => r['kind'] == '健康')['temperature'],
        android ? 36.2 : 36.6,
      );
      final original =
          rows.singleWhere((r) => r['photo'] != null)['photo'] as String;
      expect(
        sha256.convert(base64Decode(original)).toString(),
        await vault.read(key: marker),
      );
      await start();
      await hit('时光');
      expect(find.textContaining('虚构健康记录'), findsWidgets);
      expect(find.text('收起合影'), findsNothing);
      expect(find.text('打开伴侣合影'), findsNothing);
      debugPrint('COLD125 OK');
      return;
    }
    final who = android ? '甲' : '乙';
    final them = android ? '乙' : '甲';
    final me = await testAccount(
      repo,
      '139000$run${android ? 1 : 2}',
      '虚构$who',
    );
    if (android) {
      debugPrint('PAIR125 ${me.profile.yangyangId}');
      await repo.authenticated((api, token) async {
        for (var i = 0; i < 300; i++) {
          final invitations = (await api.myInvitations(token)).items;
          if (invitations.isNotEmpty) {
            await api.acceptPartner(
              InvitationAction(invitationId: invitations.single.invitationId),
              token,
            );
            return;
          }
          await Future<void>.delayed(const Duration(seconds: 1));
        }
        fail('邀请超时');
      });
    } else {
      await repo.authenticated(
        (api, token) => api.invitePartner(
          PartnerRequest(
            yangyangId: const String.fromEnvironment('ANDROID_ID'),
            requestId: const Uuid().v4(),
            intent: 'new_family',
          ),
          token,
        ),
      );
      await Future<void>.delayed(const Duration(seconds: 3));
    }
    final h = await repo.authenticated(
      (a, t) async => (await a.localFamilies(t)).items.single,
    );
    final id = (await repo.diaryOwner())!;
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawColor(
      ui.Color(android ? 0xffff0000 : 0xff0000ff),
      ui.BlendMode.src,
    );
    canvas.drawRect(
      const ui.Rect.fromLTWH(64, 0, 32, 64),
      ui.Paint()..color = const ui.Color(0xff00ff00),
    );
    final picture = recorder.endRecording();
    final source = await picture.toImage(96, 64);
    picture.dispose();
    final raw = (await source.toByteData(format: ui.ImageByteFormat.png))!;
    source.dispose();
    final png = base64Encode(
      raw.buffer.asUint8List(raw.offsetInBytes, raw.lengthInBytes),
    );
    Future<void> verifyPixels(bool red) async {
      final image = t.widget<RawImage>(find.byType(RawImage)).image!;
      final pixels = (await image.toByteData())!;
      final start = (image.width * 16 + 16) * 4;
      expect(pixels.getUint8(start + (red ? 0 : 2)), greaterThan(220));
      expect(pixels.getUint8(start + (red ? 2 : 0)), lessThan(30));
      expect(
        pixels.getUint8((image.width * 16 + 80) * 4 + 1),
        greaterThan(220),
      );
    }

    await diaryRows(
      id,
      appendActive: () => true,
      append: {
        'author': id,
        'journalFamily': h.familyId,
        'kind': '时光日记',
        'subject': '自己',
        'body': '虚构私密$who',
        'time': DateTime.now().toIso8601String(),
        'photo': png,
        'photoHash': sha256.convert(utf8.encode(png)).toString(),
      },
    );

    await diaryRows(
      id,
      appendActive: () => true,
      append: {
        'author': id,
        'journalFamily': h.familyId,
        'kind': '健康',
        'temperature': android ? 36.2 : 36.6,
        'subject': '自己',
        'body': '虚构健康记录$who',
        'time': DateTime.now().toIso8601String(),
      },
    );
    final scope = PhotoScope(family: h.familyId, member: h.member);
    final devices = await repo.authenticated((a, t) => a.photoBoard(scope, t));
    final target = devices.devices.singleWhere((d) => d.member != h.member);
    Future<PhotoInfo> give(String asset) => repo.authenticated(
      (a, t) => a.changePhoto(
        PhotoChange(
          family: h.familyId,
          member: h.member,
          asset: asset,
          target: target.target,
          recipient: target.member,
          version: 0,
          access: 'original',
          data: png,
          digest: sha256.convert(base64Decode(png)).toString(),
        ),
        t,
      ),
    );
    final own = await give(const Uuid().v4());
    expect(
      (await diaryRows(id)).singleWhere((r) => r['photo'] != null)['photo'],
      png,
    );
    await start();
    await hit('时光');
    for (var i = 0; i < 2; i++) {
      await hit('分享为伴侣合影');
      await hit('${h.name} · ${h.familyId.substring(0, 8)}');
      final confirm = find.textContaining('确认分享给 虚构$them');
      for (var i = 0; i < 80 && confirm.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      await Scrollable.ensureVisible(t.element(confirm));
      await t.pumpAndSettle();
      await t.tap(confirm);
      if (i == 0) {
        await wait('已隐藏合影，请联网重新核对');
        await t.tap(find.byType(BackButton));
        await t.pumpAndSettle();
      } else {
        await wait('撤回合影');
        await t.pump(const Duration(milliseconds: 500));
        await wait('撤回合影');
        expect(link.returned, isNotNull);
        expect(link.returned, link.saved);
        expect(find.text('撤回合影'), findsOneWidget);
      }
    }

    await t.tap(find.byType(BackButton));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('更多时光选项'));
    await t.pumpAndSettle();
    await hit('两个人的合影');
    await hit('${h.name} · ${h.familyId.substring(0, 8)}');
    await hit('打开伴侣合影');
    await wait('收起合影');
    await t.pump(const Duration(milliseconds: 500));
    expect(find.byType(RawImage), findsWidgets);
    expect(find.textContaining('虚构私密$them'), findsNothing);
    await verifyPixels(!android);
    debugPrint('OPEN125 $who ${DateTime.now()}');
    Future<void> act(String action, int version) async {
      await repo.authenticated(
        (a, t) => a.managePartnership(
          PartnershipAction(
            familyId: h.familyId,
            action: action,
            rosterVersion: version,
          ),
          t,
        ),
      );
      debugPrint('ACT125 $action ${DateTime.now()}');
    }

    if (android) {
      if (const bool.fromEnvironment('CUT')) {
        await wait('已隐藏合影，请联网重新核对', ticks: 500);
        debugPrint('OFF125 ${DateTime.now()}');
        expect(find.byType(RawImage), findsNothing);
        await t.pump(const Duration(seconds: 6));
        await hit('联网重新核对');
        await hit('打开伴侣合影');
        await wait('收起合影');
      }
      await t.pump(const Duration(seconds: 4));
      await act('stop', 1);
      await t.pump(const Duration(seconds: 3));
      expect(find.text('撤回合影'), findsNothing);
      expect(find.text('收起合影'), findsOneWidget);
    } else {
      for (var i = 0; i < 900 && find.text('收起合影').evaluate().isNotEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      debugPrint('STOP125 ${DateTime.now()}');
      expect(find.byType(RawImage), findsNothing);
      expect(find.text('撤回合影'), findsOneWidget);
      await t.pump(const Duration(seconds: 5));
      await act('end', 2);
    }
    await wait('当前没有有效伴侣关系');
    debugPrint('END125 $who ${DateTime.now()}');
    expect(find.byType(RawImage), findsNothing);
    await t.tap(find.byType(BackButton));
    await t.pumpAndSettle();
    await t.scrollUntilVisible(
      find.text('分享为伴侣合影'),
      300,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await t.pumpAndSettle();
    await t.pump(const Duration(milliseconds: 500));
    expect(find.textContaining('虚构私密$who'), findsWidgets);
    expect(find.textContaining('虚构私密$them'), findsNothing);
    expect(find.textContaining('虚构健康记录$them'), findsNothing);
    expect(find.textContaining('虚构健康记录$who'), findsWidgets);
    expect(find.byType(RawImage), findsWidgets);
    await verifyPixels(android);
    final rows = await diaryRows(id);
    expect(rows.singleWhere((r) => r['photo'] != null)['photo'], png);
    expect(rows.any((r) => r['body'].toString().contains(them)), isFalse);
    expect(
      rows.singleWhere((r) => r['kind'] == '健康')['temperature'],
      android ? 36.2 : 36.6,
    );
    final history = await repo.authenticated((a, t) => a.photoBoard(scope, t));
    expect(history.devices.any((d) => d.member == target.member), isFalse);
    final other = history.items.singleWhere((i) => i.recipient == scope.member);
    final original = await repo.authenticated(
      (a, t) => a.readPhotoFile(
        PhotoRead(
          family: h.familyId,
          member: h.member,
          asset: other.asset,
          version: other.version,
          kind: 'original',
        ),
        t,
      ),
    );
    expect(
      sha256.convert(base64Decode(original.data)).toString(),
      other.digest,
    );
    expect(other.digest, isNot(own.digest));
    expect((await give(own.asset)).asset, own.asset);
    await expectLater(
      give(const Uuid().v4()),
      throwsA(isA<ApiFailure>().having((e) => e.code, 'code', 'unavailable')),
    );
    await vault.write(key: marker, value: own.digest);
    debugPrint('DONE125 $who');
  }, timeout: const Timeout(Duration(minutes: 8)));
}

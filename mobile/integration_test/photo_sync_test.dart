import 'album_history.dart';
import 'accounts.dart';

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
  testWidgets('从首页进入时光核对照片同步', (t) async {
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

    const history = bool.fromEnvironment('ALBUM_HISTORY');
    const cold = bool.fromEnvironment('PHOTO_COLD');
    const marker = 'test.photo117';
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
      await hit('同步照片');
      await t.pumpAndSettle();
      for (int i = 0; i < 80 && find.text('原图已同步').evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('原图已同步'), findsOneWidget);
      expect(find.textContaining('权限可能变化'), findsOneWidget);
      await vault.delete(key: marker);
      debugPrint('COLD117 OK');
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
    final devices = await api.photoBoard(scope, author.token);
    final receiver = devices.devices.singleWhere((d) => d.member == h.member);
    final id = (await repo.diaryOwner())!;
    const png =
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';
    debugPrint('PNG ${sha256.convert(base64Decode(png))}');
    await diaryRows(
      id,
      appendActive: () => true,
      append: {
        'author': id,
        'journalFamily': h.familyId,
        'kind': '时光日记',
        'subject': '自己',
        'body': '虚构故事115',
        'time': DateTime.now().toIso8601String(),
        'photo': png,
      },
    );
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await t.pumpAndSettle();
    await hit('时光');
    await hit('选择照片同步权限');
    await hit('${h.name} · ${h.familyId.substring(0, 8)}');
    await hit('仅发预览');
    await hit('确认发送');
    await hit('撤回照片');
    expect(link.uploaded, isNotNull);
    expect(link.uploaded, isNot(png));
    final asset = const Uuid().v4();
    final digest = sha256.convert(base64Decode(png)).toString();
    Future<void> change(String access, int version) async {
      await api.changePhoto(
        PhotoChange(
          family: h.familyId,
          member: peer.member,
          recipient: h.member,
          target: receiver.target,
          asset: asset,
          version: version,
          access: access,
          data: version == 0 ? png : '',
          digest: digest,
        ),
        author.token,
      );
    }

    await change('original', 0);
    await hit('联网核对 / 重试');
    await hit('查看预览');

    Future<void> waitFor(String label) async {
      for (int i = 0; i < 80 && find.text(label).evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.text(label), findsOneWidget);
    }

    await waitFor('仅缓存预览');
    for (final f in ['interrupt', 'corrupt']) {
      link.fault = f;
      await hit('下载原图');
      await waitFor(f == 'interrupt' ? '网络中断，请重试' : '校验或保存失败，请重试');
      expect(find.text('原图已同步'), findsNothing);
      await hit('联网核对 / 重试');
    }
    await hit('下载原图');
    await waitFor('原图已同步');
    if (history) {
      await endAlbum(api, author, scope, suffix, png, digest, receiver);
      await hit('联网核对 / 重试');
      await waitFor('清除本机同步副本');
      expect(find.textContaining('虚构小雨'), findsNothing);
      await t.tap(find.byType(BackButton));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('更多时光选项'));
      await t.pumpAndSettle();
      await hit('同步照片');
      await hit('${h.name} · ${h.familyId.substring(0, 8)}');
      await waitFor('原图已同步');
      final mine = await repo.authenticated(
        (a, t) =>
            a.coupleBoard(PhotoScope(family: h.familyId, member: h.member), t),
      );
      expect(mine.contacts.length, 4);
      expect(
        mine.contacts.every((e) => e.sent + e.received + e.revoked == 0),
        isTrue,
      );
      expect(
        (await diaryRows(id)).singleWhere((r) => r['photo'] != null)['photo'],
        png,
      );
      debugPrint('ALBUM126 retained');
    }
    if (cold) {
      await vault.write(key: marker, value: 'ready');
      debugPrint('COLD117 READY');
      return;
    }
    link.offline = true;
    Navigator.pop(t.element(find.text('原图已同步')));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('更多时光选项'));
    await t.pumpAndSettle();
    await hit('同步照片');
    await t.pumpAndSettle();
    await waitFor('原图已同步');
    expect(find.textContaining('权限可能变化'), findsOneWidget);
    final prefix = await repo.authenticated(
      (a, t) async => IdentityRepository.photoPrefix(t),
    );
    final key = '$prefix.${h.familyId}.${h.member}';
    final cache = jsonDecode((await vault.read(key: key))!);
    cache['time'] = DateTime.now()
        .toUtc()
        .subtract(const Duration(hours: 24) - const Duration(seconds: 3))
        .toIso8601String();
    await vault.write(key: key, value: jsonEncode(cache));
    await hit('联网核对 / 重试');
    await waitFor('原图已同步');
    await waitFor('离线授权已到期，请联网核对');
    expect(find.text('原图已同步'), findsNothing);
    expect(await vault.read(key: key), isNull);
    link.offline = false;
    await hit('联网核对 / 重试');
    await hit('下载原图');
    await waitFor('原图已同步');
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await t.pump();
    expect(find.text('原图已同步'), findsNothing);
    await change('preview', 1);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pump();
    await waitFor('查看预览');
    expect(find.text('原图已同步'), findsNothing);
    expect(find.text('下载原图'), findsNothing);
    await hit('查看预览');
    await waitFor('仅缓存预览');
    await change('revoked', 2);
    await hit('联网核对 / 重试');
    await waitFor('清除本机同步副本');
    expect(find.text('仅缓存预览'), findsNothing);
    await hit('清除本机同步副本');
    await waitFor('已清除本机同步副本');
    await hit('联网核对 / 重试');
    await waitFor('清除本机同步副本');

    Future<void> checkContacts(CoupleBoard data) async {
      await t.tap(find.byTooltip('更多时光选项'));
      await t.pumpAndSettle();
      await hit('两个人的合影');
      await hit('${h.name} · ${h.familyId.substring(0, 8)}');
      for (final row in data.contacts) {
        final role = const {
          'maternal_grandmother': '外婆',
          'maternal_grandfather': '外公',
          'paternal_grandmother': '奶奶',
          'paternal_grandfather': '爷爷',
        }[row.role];
        final text =
            '小禾的$role · 同名长辈 · ${row.member.substring(0, 8)} 已连接\n我发出的有效授权 ${row.sent} · 本机收到 0 · 已撤销 ${row.revoked}';
        for (var i = 0; i < 20 && find.text(text).evaluate().isEmpty; i++) {
          await t.pump(const Duration(milliseconds: 100));
        }
        if (find.text(text).evaluate().isEmpty) {
          await t.scrollUntilVisible(
            find.text(text),
            150,
            scrollable: find
                .descendant(
                  of: find.byType(ListView),
                  matching: find.byType(Scrollable),
                )
                .first,
            maxScrolls: 8,
          );
        }
        expect(find.text(text), findsOneWidget);
      }
      debugPrint('CONTACT126 ${data.contacts.map((e) => e.sent).join()}');
    }

    if (history) {
      await t.tap(find.byType(BackButton));
      await t.pumpAndSettle();
      await checkContacts(
        await repo.authenticated(
          (a, t) => a.coupleBoard(
            PhotoScope(family: h.familyId, member: h.member),
            t,
          ),
        ),
      );
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
    }
    await repo.signOut();
    expect(
      (await vault.readAll()).keys.where((k) => k.startsWith(prefix)),
      isEmpty,
    );
    if (history) {
      // Simulate opening the other already authenticated test device.
      await vault.write(
        key: IdentityRepository.sessionKey,
        value: author.token,
      );
      await repo.restore();
      final second = ProviderContainer(
        overrides: [identityProvider.overrideWithValue(repo)],
      );
      addTearDown(second.dispose);
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: second,
          child: const YangYangApp(),
        ),
      );
      await t.pumpAndSettle();
      await hit('时光');
      expect(find.textContaining('虚构故事115'), findsNothing);
      await checkContacts(await api.coupleBoard(scope, author.token));
    }
  });
}

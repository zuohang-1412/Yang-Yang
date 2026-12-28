import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:yangyang/features/archive_marks.dart';
import 'package:yangyang/features/diary_store.dart';

import 'accounts.dart';

import 'dart:async';

import 'package:uuid/uuid.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Link extends Transport {
  final reads = <Object?>[];
  bool offline = false;
  Completer<void>? hold;
  final arrived = Completer<void>();
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (path == '/v1/photos/read') reads.add(body?['kind']);
    if (offline) throw const ApiFailure('network');
    final result = await super.send(method, path, body: body, token: token);
    if (path == '/v1/photos/read' && hold != null) {
      if (!arrived.isCompleted) arrived.complete();
      await hold!.future;
    }
    return result;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('时光相册逐年回顾、断网冷启及撤权', (t) async {
    const fixture = int.fromEnvironment('YY_FIXTURE');
    final vault = FlutterSecureStorage(
      aOptions: AndroidOptions(storageNamespace: 'recall$fixture'),
      iOptions: IOSOptions(
        accountName: 'recall$fixture',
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
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle();
      await t.pump(const Duration(milliseconds: 400));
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

    expect(fixture, inInclusiveRange(1000, 9999));
    final suffix = '313$fixture';
    const cold = bool.fromEnvironment('READ_BACK');
    expect(Uri.parse(Transport.origin).host, '127.0.0.1');
    final peerLink = Transport();
    addTearDown(peerLink.close);
    final api = ApiClient(peerLink);
    Future<void> start() async {
      await t.pumpWidget(
        UncontrolledProviderScope(container: c, child: const YangYangApp()),
      );
      await t.pumpAndSettle();
    }

    final now = DateTime.now();
    final year = now.year - 4;
    Future<void> see(String text) async {
      for (var i = 0; i < 100 && find.text(text).evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.text(text), findsWidgets, reason: text);
    }

    Future<void> open() async {
      await hit('时光');
      await t.pump(const Duration(seconds: 1));
      await t.tap(find.byTooltip('按分类'));
      await t.pumpAndSettle();
      await hit('相册');
      await hit('回看往年今天');
      await see('本人相册');
    }

    // The login namespace survives restarts. Bridge only this isolated
    // loopback origin into the account diary's storage.
    const diary = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final keys = [IdentityRepository.sessionKey, IdentityRepository.bindingKey];
    if (cold) {
      expect(await vault.containsKey(key: keys.first), isTrue);
      link.offline = true;
      await start();
      expect(find.text('$year 年'), findsNothing);
      link.offline = false;
      await hit('重新连接');
      await open();
      await see('1 / 3');
      await repo.signOut();
      await testAccount(repo, '139${suffix}3', '虚构新账号');
      await t.pumpAndSettle();
      expect(find.text('$year 年'), findsNothing);
      return;
    }
    final owner = (await testAccount(
      repo,
      '139${suffix}1',
      '虚构禾',
    )).profile.yangyangId;
    for (final k in keys) {
      expect(await diary.containsKey(key: k), isFalse);
      await diary.write(
        key: k,
        value: await vault.read(key: k),
      );
    }
    final author = await testSession(api, '139${suffix}2', '虚构小雨');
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
    final h = (await api.localFamilies(author.token)).items.single;
    final target = (await api.mediaBoard(
      MediaScope(family: h.familyId, member: h.member),
      author.token,
    )).devices.single;
    const png =
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';
    Map<String, dynamic> row(String id, int y) => {
      'author': id,
      'kind': '时光日记',
      'subject': '自己',
      'body': '虚构合影',
      'time': DateTime(y, now.month, now.day, 12).toIso8601String(),
      'photo': png,
    };
    for (final y in [year, year, year - 4, now.year]) {
      await diaryRows(owner, append: row(owner, y), appendActive: () => true);
    }
    final record = const Uuid().v4();
    await api.writePrivateRecords(
      RecordChanges(
        importing: false,
        items: [
          RecordUpdate(
            kind: 'diary',
            record: record,
            version: 0,
            payload: jsonEncode(row(author.profile.yangyangId, year)),
          ),
        ],
      ),
      author.token,
    );
    Future<PhotoInfo> send(String access) => api.shareRecordMedia(
      RecordMediaShare(
        family: h.familyId,
        member: h.member,
        asset: const Uuid().v4(),
        recipient: target.member,
        target: target.target,
        record: record,
        video: false,
        access: access,
        digest: sha256.convert(base64Decode(png)).toString(),
      ),
      author.token,
    );
    Future<void> stop(PhotoInfo grant) => api.stopMedia(
      SentMedia(
        family: h.familyId,
        member: h.member,
        kind: 'photo',
        asset: grant.asset,
        version: grant.version,
      ),
      author.token,
    );
    final grant = await send('original');
    await start();
    await open();
    await see('1 / 3');
    expect(find.text('${year - 1} 年'), findsNothing);
    await t.tap(find.byTooltip('下一张'));
    await see('2 / 3');
    await hit('${year - 4} 年');
    await see('3 / 3');
    await hit('不再回顾这张照片');
    await see('1 / 2');
    await hit('在本机开启回顾');
    await see('在本机开启回顾');
    expect(find.text('$year 年'), findsNothing);
    await hit('在本机开启回顾');
    await see('1 / 2');
    await hit('恢复本机屏蔽的回顾');
    await see('1 / 3');
    final rows = await diaryRows(owner);
    expect(rows.length, 4);
    final marks = ArchiveMarks(owner);
    final id = rows.singleWhere(
      (r) => r['time'].toString().startsWith('${year - 4}'),
    )['id'];
    await marks.setLocal(id, true);
    await hit('$year 年');
    await see('1 / 2');
    await marks.setLocal(id, false);
    await marks.sync(repo, row: id);
    await hit('$year 年');
    await see('1 / 2');
    await marks.sync(repo, row: id, value: false);
    final home = (await repo.authenticated((a, t) => a.localFamilies(t)))
        .items
        .single;
    await hit(home.name);
    await see('分享照片 · 仅展示预览');
    expect(link.reads, isNotEmpty);
    expect(link.reads, everyElement('preview'));
    await stop(grant);
    await t.pump(const Duration(seconds: 6));
    await see('往年今天没有可回看的照片');
    expect(find.text('1 / 1'), findsNothing);
    expect(find.text('$year 年'), findsNothing);
    final second = await send('preview');
    link.hold = Completer();
    await hit(home.name);
    await link.arrived.future.timeout(const Duration(seconds: 8));
    await stop(second);
    link.hold!.complete();
    await see('重新核对');
    expect(link.reads, everyElement('preview'));
    expect(find.text('分享照片 · 仅展示预览'), findsNothing);
    await hit('重新核对');
    await see('1 / 3');
  });
}

import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:uuid/uuid.dart';

import 'accounts.dart';

import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/backup_copy.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Network extends Transport {
  bool offline = false, lose = false;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) throw const ApiFailure('network');
    final reply = await super.send(method, path, body: body, token: token);
    if (lose && body?['confirm'] != '' && path.endsWith('/backups/family')) {
      lose = false;
      throw const ApiFailure('network');
    }
    return reply;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('空白会话逐项恢复家庭引用', (t) async {
    const phone = String.fromEnvironment('FAMILY_PHONE');
    expect(phone, hasLength(11));
    final net = _Network();
    addTearDown(net.close);
    const storage = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final repo = IdentityRepository(ApiClient(net), storage);
    final marker = 'family-restore-$phone';
    if (await storage.read(key: marker) != null) {
      final owner = (await repo.diaryOwner())!;
      await expectLater(
        repo.authenticated((a, t) => a.lifeBoard(t)),
        throwsA(isA<ApiFailure>()),
      );
      expect((await diaryRows(owner)).single['cents'], 1234);
      // Standalone Android launches do not forward the test binding's output.
      if (Platform.isAndroid) {
        await File('${Directory.systemTemp.path}/family-cold-ok')
            .writeAsString('ok', flush: true);
      }
      debugPrint('FAMILY_OFFLINE_OK');
      return;
    }
    final c = ProviderContainer(
      overrides: [identityProvider.overrideWithValue(repo)],
    );
    addTearDown(c.dispose);
    if (const bool.fromEnvironment('SEED')) {
      final owner = (await testAccount(repo, phone, '虚构')).profile.yangyangId;
      final peerApi = ApiClient(Transport());
      addTearDown(peerApi.transport.close);
      final peer = await testSession(
        peerApi,
        '138${phone.substring(3)}',
        '虚构家人',
      );
      final invite = await peerApi.invitePartner(
        PartnerRequest(
          yangyangId: owner,
          requestId: const Uuid().v4(),
          intent: 'new_family',
        ),
        peer.token,
      );
      await repo.authenticated(
        (a, t) => a.acceptPartner(
          InvitationAction(invitationId: invite.invitationId),
          t,
        ),
      );
      Future<LifeScope> enable(ApiClient a, String t) async {
        final scope = (await a.lifeBoard(t)).scopes.single;
        return a.changeLifeScope(
          LifeScope.fromJson({...scope.toJson(), 'enabled': true}),
          t,
        );
      }

      final family = await repo.authenticated(enable);
      await enable(peerApi, peer.token);
      LifeRequest story(String from, String to, String body) => LifeRequest(
        author: from,
        family: family.family,
        rosterVersion: family.revision,
        record: const Uuid().v4(),
        version: 0,
        readers: [LifeReader(publicId: to)],
        content: body,
      );

      final rows = [
        for (final body in ['保留', '撤回', '过期'])
          story(owner, peer.profile.yangyangId, body),
      ];
      for (final row in rows) {
        await repo.authenticated((a, t) => a.syncLife(row, t));
      }
      await createArchive(
        owner,
        family.family,
        '',
        utf8.encode(
          jsonEncode({
            'owner': owner,
            'scope': family.family,
            'items': [
              for (final row in rows)
                {'id': row.record, 'version': 0, 'body': row.content},
            ],
          }),
        ),
        (r) => repo.authenticated((a, t) => a.backupBlock(r, t)),
        () async => true,
      );
      await repo.authenticated(
        (a, t) =>
            a.stopLife(StopLife(author: owner, record: rows[1].record), t),
      );
      await repo.authenticated(
        (a, t) => a.syncLife(
          LifeRequest.fromJson({
            ...rows.last.toJson(),
            'version': 1,
            'content': '更新',
          }),
          t,
        ),
      );
      await repo.signOut();
      return;
    }
    final owner = (await repo.login(phone, testPassword)).profile.yangyangId;
    expect(await diaryRows(owner), isEmpty);
    final device = await repo.authenticated((a, t) => a.deviceBoard(t));
    if (!device.here.trusted) {
      await repo.authenticated(
        (a, t) => a.approveDevice(
          DeviceApproval(
            password: testPassword,
            recover: true,
            code: device.here.code,
          ),
          t,
        ),
      );
    }
    Future<LifeBoard> board() => repo.authenticated((a, t) => a.lifeBoard(t));
    final before = (await board()).scopes.single;
    expect(before.enabled, false);
    final scope = await repo.authenticated(
      (a, t) => a.changeLifeScope(
        LifeScope.fromJson({...before.toJson(), 'enabled': true}),
        t,
      ),
    );
    expect((await board()).items, isEmpty);
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    Future<void> hit(Finder f) async {
      for (int i = 0; i < 80 && !t.any(f); i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(f, findsWidgets);
      await Scrollable.ensureVisible(t.element(f.last), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(f.last);
      await t.pumpAndSettle();
    }

    await hit(find.byTooltip('提醒与免打扰'));
    await hit(find.byTooltip('免费额度'));

    await hit(find.text('核对同步和备份内容'));
    Future<void> preview() async {
      await hit(find.text('校验恢复清单 · ${scope.family}'));
      await hit(find.text('生成恢复清单'));
    }

    await preview();
    await hit(find.text('取消恢复'));
    expect((await board()).items, isEmpty);
    net.offline = true;
    await preview();
    await t.pump(const Duration(seconds: 1));
    expect(find.textContaining('未写入'), findsOneWidget);
    net.offline = false;
    for (final lose in [true, false]) {
      if (!lose) {
        await diaryRows(
          owner,
          appendActive: () => true,
          append: {
            'author': owner,
            'kind': '账目',
            'subject': '自己',
            'body': '虚构车票',
            'cents': 1234,
            'time': DateTime.now().toIso8601String(),
          },
        );
        expect((await diaryRows(owner)).single['cents'], 1234);
      }
      await preview();
      await t.pump(const Duration(seconds: 1));
      expect(find.textContaining('缺件 2'), findsOneWidget);
      expect(find.textContaining('获准引用 1'), findsOneWidget);
      net.lose = lose;
      await hit(find.text('确认恢复家庭引用'));
      await t.pump(const Duration(seconds: 1));
      expect(find.textContaining(lose ? '回执未到' : '家庭引用已恢复'), findsOneWidget);
      final after = await board();
      expect(after.items.single.content, '保留');
      expect(after.scopes.single.toJson(), scope.toJson());
      if (lose) {
        expect(await diaryRows(owner), isEmpty);
      } else {
        expect((await diaryRows(owner)).single['cents'], 1234);
      }
    }
    Navigator.of(t.element(find.textContaining('家庭引用已恢复')))
        .popUntil((route) => route.isFirst);
    await t.pumpAndSettle();
    await hit(find.text('时光'));
    Future<void> view() async {
      await hit(find.byTooltip('更多时光选项'));
      await hit(find.text('联网核对同步文字'));
      await t.pump(const Duration(seconds: 1));
      expect(find.text('生活内容同步'), findsOneWidget);
      expect(find.text('保留'), findsOneWidget);
      for (final hidden in ['撤回', '过期', '更新']) {
        expect(find.text(hidden), findsNothing);
      }
    }

    await view();
    net.offline = true;
    await t.pump(const Duration(seconds: 4));
    await t.pumpAndSettle();
    expect(find.text('保留'), findsNothing);
    net.offline = false;
    await view();
    await repo.authenticated(
      (a, t) => a.changeLifeScope(
        LifeScope.fromJson({...scope.toJson(), 'enabled': false}),
        t,
      ),
    );
    expect((await board()).items, isEmpty);
    await t.pump(const Duration(seconds: 4));
    await t.pumpAndSettle();
    expect(find.text('保留'), findsNothing);
    await hit(find.byTooltip('更多时光选项'));
    await hit(find.text('联网核对同步文字'));
    await t.pump(const Duration(seconds: 1));
    expect(find.text('暂无可查看的同步文字'), findsOneWidget);
    await storage.write(key: marker, value: 'ok');
  });
}

import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:yangyang/features/diary_store.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'accounts.dart';

void main() => exercise(false);
void exercise(bool visibility, {bool sync = false}) {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // Let iOS finish publishing its initial accessibility state before the test.
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('成员回看与换号', (t) async {
    final story = sync
        ? '虚构风筝 ${DateTime.now().microsecondsSinceEpoch}'
        : '虚构风筝';
    final c = ProviderContainer();
    addTearDown(c.dispose);
    c.listen(identityProvider, (_, _) {});
    final repo = c.read(identityProvider);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final marker = sync
        ? "test.life.800"
        : visibility
        ? 'test.diary.705'
        : 'test.diary.704b';
    final previous = await vault.read(key: marker);
    final cold = !sync && previous != null;
    if (!cold) {
      await testAccount(
        repo,
        Platform.isIOS
            ? (sync
                  ? '13900008313'
                  : visibility
                  ? '13900009613'
                  : '13900009813')
            : (sync
                  ? '13900008314'
                  : visibility
                  ? '13900009614'
                  : '13900009814'),
        '禾',
      );
    }
    Future<void> prepareSync() async {
      await repo.authenticated((api, token) async {
        final board = await api.deviceBoard(token);
        if (board.here.trusted) return;
        expect(board.canRecover, isTrue);
        await api.approveDevice(
          DeviceApproval(
            password: testPassword,
            code: board.here.code,
            recover: true,
          ),
          token,
        );
      });
    }

    if (sync) await prepareSync();
    final owner = (await repo.diaryOwner())!;
    if (!cold) {
      final client = http.Client();
      addTearDown(client.close);
      final api = ApiClient(Transport(client));
      final author = await testSession(
        api,
        Platform.isIOS
            ? (sync
                  ? '13900008303'
                  : visibility
                  ? '13900009603'
                  : '13900009803')
            : (sync
                  ? '13900008304'
                  : visibility
                  ? '13900009604'
                  : '13900009804'),
        '小禾',
      );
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
      if (sync) await api.signOut(author.token);
    }
    if (!cold) {
      final home = (await repo.authenticated((a, t) => a.myRosters(t)))
          .items
          .single;
      final second = home.people.firstWhere((p) => p.name != '小禾');
      for (final linked in [false, true]) {
        await diaryRows(
          owner,
          append: {
            'author': owner,
            'subject': linked ? '禾' : '小禾',
            if (linked) 'memberKey': 'member:${home.familyId}:${second.ref}',
            'body': linked ? '乙的纸船' : '手填旧事',
            'date': false,
            'backup': false,
            'time': DateTime.now().toIso8601String(),
          },
        );
      }
    }
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await t.pumpAndSettle();
    Future<void> tap(String s) async {
      final f = find.text(s);
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await tap('私人日记');
    for (int i = 0; i < 60 && find.byType(TextField).evaluate().isEmpty; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }

    Future<void> hit(Finder f) async {
      for (var i = 0; i < 100 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    if (sync) {
      await hit(find.text('联网核对同步文字'));
      await hit(find.text('关闭'));
      expect(
        (await repo.authenticated((a, t) => a.lifeBoard(t)))
            .scopes
            .single
            .enabled,
        isFalse,
      );
      await hit(find.text('联网核对同步文字'));
      await hit(find.text('确认本机接收'));
      await hit(find.text('本机已开启接收，仅限之后的新分享'));
    }
    if (!cold) {
      await tap('选择家庭成员');
      await hit(find.textContaining('小禾 ·').first);
      await t.enterText(find.byType(TextField).last, story);
      if (visibility) {
        expect(find.text('可见范围 · 仅自己'), findsOneWidget);
        await tap('选择接收人');
        await hit(find.textContaining('接收人 · 小禾'));
      }
      await tap('保存到本机');
      for (
        var i = 0;
        i < 100 && find.text('已加密保存在本机').evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 100));
      }
    }
    await hit(
      find.widgetWithText(
        ChoiceChip,
        (await diaryRows(owner)).first['subject'],
      ),
    );
    await tap('昨天');
    expect(find.text('该对象在当前范围内没有记录'), findsOneWidget);
    await tap('今天');
    expect(find.text(story), findsOneWidget);
    final row = (await diaryRows(owner)).first;
    if (visibility) {
      expect(row['recipients'], hasLength(1));
      expect(find.textContaining('未发送'), findsWidgets);
      expect((await diaryRows(owner)).last['recipients'], isNull);
    }
    if (sync) {
      Future<int> copies() async =>
          (await repo.authenticated((a, t) => a.lifeBoard(t))).items
              .where((e) => e.record == row['id'])
              .length;
      await hit(find.text('预览生活内容同步').first);
      await hit(find.text('取消'));
      expect(await copies(), 0);
      await hit(find.text('预览生活内容同步').first);
      await hit(find.text('确认同步'));
      for (var i = 0; i < 100 && find.text('已同步所选文字').evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('已同步所选文字'), findsOneWidget);
      expect(await copies(), 1);
    }
    expect(row['author'], owner);
    expect(row['memberKey'], startsWith('member:'));
    if (!cold) {
      await repo.signOut();
      await t.pumpAndSettle();
      expect(find.text('全部对象'), findsNothing);
      expect(find.text(story), findsNothing);
      await testAccount(
        repo,
        Platform.isIOS
            ? (sync
                  ? '13900008323'
                  : visibility
                  ? '13900009623'
                  : '13900009823')
            : (sync
                  ? '13900008324'
                  : visibility
                  ? '13900009624'
                  : '13900009824'),
        '阿远',
      );
      expect(await diaryRows((await repo.diaryOwner())!), isEmpty);
      await repo.signOut();
      await repo.login(
        Platform.isIOS
            ? (sync
                  ? '13900008313'
                  : visibility
                  ? '13900009613'
                  : '13900009813')
            : (sync
                  ? '13900008314'
                  : visibility
                  ? '13900009614'
                  : '13900009814'),
        testPassword,
      );
      expect((await diaryRows((await repo.diaryOwner())!)).first, row);
      if (sync) {
        await repo.signOut();
        await repo.login(
          Platform.isIOS ? '13900008303' : '13900008304',
          testPassword,
        );
        await prepareSync();
        await t.pumpWidget(const SizedBox());
        await t.pumpAndSettle();
        final reader = ProviderContainer();
        addTearDown(reader.dispose);
        await t.pumpWidget(
          UncontrolledProviderScope(
            container: reader,
            child: const YangYangApp(),
          ),
        );
        await t.pumpAndSettle();
        await hit(find.text('私人日记'));
        for (
          var i = 0;
          i < 50 && find.text('联网核对同步文字').evaluate().isEmpty;
          i++
        ) {
          await t.pump(const Duration(milliseconds: 100));
        }
        expect(
          find.text('联网核对同步文字'),
          findsOneWidget,
          reason: t
              .widgetList<Text>(find.byType(Text))
              .map((e) => e.data)
              .join('|'),
        );
        await hit(find.text('联网核对同步文字'));
        await hit(find.text('确认本机接收'));
        await hit(find.text('本机已开启接收，仅限之后的新分享'));
        await hit(find.text('联网核对同步文字'));
        await hit(find.text('暂无可查看的同步文字'));
        expect(find.text(story), findsNothing);
        await hit(find.text('关闭'));
        final fresh = '新分享 $story';
        await repo.authenticated((api, token) async {
          final scope = (await api.lifeBoard(token)).scopes.single;
          await api.syncLife(
            LifeRequest(
              author: scope.account,
              family: scope.family,
              rosterVersion: scope.revision,
              record: const Uuid().v4(),
              version: 0,
              readers: [LifeReader(publicId: owner)],
              content: fresh,
            ),
            token,
          );
        });
        await hit(find.text('联网核对同步文字'));
        await hit(find.text(fresh));
        expect(find.text(story), findsNothing);
        await hit(find.text('停止本机接收'));
        await hit(find.text('本机已停止接收'));
        await repo.signOut();
        return;
      }
      await vault.write(key: marker, value: owner);
    } else {
      expect(previous, owner);
      expect(find.text('文字 · 小禾'), findsOneWidget);
      await tap('删除记录');
      await tap('确认删除');
      for (
        var i = 0;
        i < 100 && find.text('已移入本机回收站').evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('该对象在当前范围内没有记录'), findsOneWidget);
      expect(find.text('乙的纸船'), findsNothing);
      expect(find.text('手填旧事'), findsNothing);
      await tap('全部对象');
      expect(find.text('乙的纸船'), findsWidgets);
      expect(find.text(story), findsNothing);
      await vault.delete(key: marker);
    }
    debugPrint('MEMBER_OK cold=$cold');
  });
}

import 'package:yangyang/features/diary_store.dart' show diaryRows;

import 'dart:convert';

import 'package:yangyang/features/reminders.dart' show alerts;

import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/anniversary.dart';
import 'package:yangyang/features/family/data/relations_repository.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'accounts.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // Let iOS finish publishing its initial accessibility state before the test.
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('纪念日与换号', (t) async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    c.listen(identityProvider, (_, _) {});
    final repo = c.read(identityProvider);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    const marker = 'test.097';
    final previous = await vault.read(key: marker);
    final cold = previous != null;
    if (!cold) {
      await testAccount(
        repo,
        Platform.isIOS ? '13900038513' : '13900038514',
        '禾',
      );
    }
    final now = DateTime.now();
    final soon = DateTime.utc(now.year, now.month, now.day + 1);
    final wedding = DateTime.utc(
      2020,
      soon.month,
      soon.day,
    ).toIso8601String().split('T').first;
    void checkDates() {
      for (final day in ['2024-02-29', wedding]) {
        expect(
          find.textContaining('$day · 已过 ${daysSince(day, DateTime.now())} 天'),
          findsOneWidget,
        );
      }
    }

    final owner = (await repo.diaryOwner())!;
    final settings = 'reminders.v1.$owner';
    if (!cold) {
      await vault.write(
        key: settings,
        value: jsonEncode({
          'rules': [
            [false, 0, 0],
            [true, 0, 0],
            [false, 0, 0],
          ],
          'seen': [],
        }),
      );
    }
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await t.pumpAndSettle();
    Future<void> tap(String s) async {
      final f = find.text(s);
      await Scrollable.ensureVisible(t.element(f), alignment: 0.4);
      await t.pumpAndSettle();
      debugPrint('STEP $s');
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await tap('私人日记');
    for (int i = 0; i < 60 && find.byType(TextField).evaluate().isEmpty; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }

    const story = '虚构的海边日记097';
    if (!cold) {
      await t.enterText(find.byType(TextField).last, story);
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle();
      await t.pump(const Duration(milliseconds: 600));
      await tap('保存到本机');
      for (int i = 0; i < 80 && !t.any(find.text('已加密保存在本机')); i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
    }
    Future<String> readStory() async =>
        (await diaryRows(owner)).singleWhere((r) => r['body'] == story)['id']
            as String;
    final original = await readStory();
    if (cold) {
      expect(await vault.read(key: '$marker.story'), original);
    } else {
      await vault.write(key: '$marker.story', value: original);
    }
    final list = t.widget<ListView>(find.byType(ListView).last).controller!;
    list.jumpTo(list.position.maxScrollExtent);
    await t.pumpAndSettle();
    await tap('纪念日');
    expect(list.offset, 0);
    expect(find.text('相识日').hitTestable(), findsOneWidget);
    Future<void> waitFor(bool Function() ready) async {
      for (int i = 0; i < 100 && !ready(); i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(ready(), isTrue);
    }

    await waitFor(
      () => t.widget<TextField>(find.byType(TextField).first).enabled == true,
    );
    if (!cold) {
      for (final item in {'相识日': '2024-02-29', '领证日': wedding}.entries) {
        await tap(item.key);
        await t.enterText(find.byType(TextField).first, item.value);
        await t.pumpAndSettle();
        FocusManager.instance.primaryFocus?.unfocus();
        await t.pumpAndSettle();
        await t.pump(const Duration(milliseconds: 600));
        await tap('保存纪念日');
        await waitFor(() => find.text('已保存到本机').evaluate().isNotEmpty);
        await tap('提前 3 天');
        await waitFor(
          () => find.textContaining(' · 提前 3 天').evaluate().isNotEmpty,
        );
      }
      await tap('提前 1 天');
      await waitFor(
        () => find.textContaining(' · 提前 1 天').evaluate().isNotEmpty,
      );
      await tap('相识日');
      await tap('取消相识日提醒');
      await waitFor(() => find.text('已取消相识日提醒').evaluate().isNotEmpty);
    }
    expect(await readStory(), original);
    expect(await anniversaryLead(owner, '相识'), isNull);
    expect(await anniversaryLead(owner, '领证'), 1);
    final due = await dueAnniversaries(owner, DateTime.now());
    expect(due.single, startsWith('anniversary:领证:'));
    if (cold) {
      await t.pump(const Duration(seconds: 3));
      final granted = await alerts.invokeMethod<bool>('authorized');
      final seen =
          jsonDecode((await vault.read(key: settings))!)['seen'] as List;
      debugPrint('ANNIVERSARY_TRIGGER granted=$granted seen=${seen.length}');
      expect(seen.length, granted == true ? 1 : 0);
    }

    if (!cold) {
      final client = http.Client();
      addTearDown(client.close);
      final api = ApiClient(Transport(client));
      final author = await testSession(
        api,
        Platform.isIOS ? '13900038503' : '13900038504',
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
    }

    if (!cold) {
      final family = (await repo.authenticated((api, t) => api.myRosters(t)))
          .items
          .single
          .familyId;
      final relations = c.read(relationsProvider);
      final before = await relations.load(family);
      final partner = before.members.singleWhere((m) => !m.isMe);
      final label = partner.personalLabel == '远远' ? '小远' : '远远';
      await relations.save(before, partner, label);
      final after = await relations.load(family);
      expect(
        after.members
            .singleWhere((m) => m.memberRef == partner.memberRef)
            .personalLabel,
        label,
      );
      await tap('写日记');
      await tap('纪念日');
      await waitFor(() => find.textContaining('领证日 · ').evaluate().isNotEmpty);
      checkDates();
      final renamed = await repo.authenticated(
        (api, token) => api.renameSelf(const Nickname(nickname: '禾苗'), token),
      );
      expect(renamed.yangyangId, owner);
      expect(renamed.nickname, '禾苗');
      await tap('写日记');
      await tap('纪念日');
      await waitFor(() => find.textContaining('领证日 · ').evaluate().isNotEmpty);
    }
    checkDates();
    if (!cold) {
      await repo.signOut();
      await t.pumpAndSettle();

      expect(find.text('保存纪念日'), findsNothing);
      await testAccount(
        repo,
        Platform.isIOS ? '13900038523' : '13900038524',
        '阿远',
      );

      expect(await anniversary((await repo.diaryOwner())!, '相识'), isNull);
      expect(await anniversaryLead((await repo.diaryOwner())!, '领证'), isNull);
      await repo.signOut();
      await repo.login(
        Platform.isIOS ? '13900038513' : '13900038514',
        testPassword,
      );

      expect(await anniversary(owner, '相识'), '2024-02-29');
      await vault.write(key: marker, value: owner);
    } else {
      expect(previous, owner);
      await vault.delete(key: marker);
    }
    debugPrint('ANNIVERSARY_OK cold=$cold');
  });
}

import 'package:yangyang/features/repeat_page.dart';

import 'dart:convert';
import 'dart:io';

import 'package:yangyang/features/reminders.dart'
    show alerts, vault, ReminderRule, ReminderBell, fingerprint;
import 'package:yangyang/features/recurring.dart';

import 'accounts.dart';

import 'package:yangyang/features/calendar.dart';
import 'package:uuid/uuid.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('共享日历重复安排保存、修改、冷启、跳过与取消', (t) async {
    const fixture = int.fromEnvironment('YY_FIXTURE');
    expect(fixture, inInclusiveRange(1000, 9999));
    final link = Transport();
    addTearDown(link.close);
    final api = ApiClient(link);
    final repo = IdentityRepository(
      api,
      FlutterSecureStorage(
        aOptions: AndroidOptions(storageNamespace: 'repeat$fixture'),
        iOptions: IOSOptions(
          accountName: 'repeat$fixture',
          accessibility: KeychainAccessibility.unlocked_this_device,
        ),
      ),
    );
    const cold = bool.fromEnvironment('READ_BACK');
    final suffix = '319$fixture';
    if (!cold) {
      final phone = '139${suffix}1';
      final owner = (await testAccount(repo, phone, '虚构禾')).profile.yangyangId;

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
    }
    final id = await repo.diaryOwner();
    expect(id, isNotNull);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: SharedCalendar(
              repo: repo,
              verify: () async => await repo.diaryOwner() == id,
              initiallyOpen: true,
            ),
          ),
        ),
      ),
    );
    Future<void> settle() async {
      await t.pumpAndSettle();
      await t.pump(const Duration(milliseconds: 500));
      await t.pumpAndSettle();
    }

    Future<void> tap(String text) async {
      await settle();
      final f = find.text(text).first;
      if (find.text(text).evaluate().isEmpty) {
        await t.scrollUntilVisible(
          find.text(text),
          300,
          scrollable: find.byType(Scrollable).first,
        );
      }
      await t.ensureVisible(f);
      await settle();
      await t.tap(f);
      await settle();
    }

    if (!const bool.fromEnvironment('BELL_ONLY')) {
      await tap('重复安排');
      if (!cold) {
        await t.enterText(find.byType(TextField).first, '虚构花期');
        await t.enterText(find.byType(TextField).at(1), '2028-01-31 09:00');
        FocusManager.instance.primaryFocus?.unfocus();
        await tap('每月');
        await tap('预览日期和提醒');
        expect(find.textContaining('2028-02-29 09:00'), findsWidgets);
        await tap('保存重复安排');
      }
      await tap('虚构花期');
      if (!cold) {
        await tap('修改');
        await t.enterText(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(TextField),
          ),
          '2028-02-01 09:00',
        );
        await tap('保存本次');
        expect(find.textContaining('2028-02-01 09:00'), findsWidgets);
      } else {
        expect(find.textContaining('2028-02-01 09:00'), findsWidgets);
        await tap('跳过');
        expect(find.textContaining('已跳过'), findsOneWidget);
        await tap('取消整组');
        expect(find.text('虚构花期'), findsNothing);
      }
    }
    if (cold && Platform.isAndroid) {
      // Dedicated emulator fixture only. Inject an enabled rule and two
      // simultaneous plans, then use the real foreground bell and channel.
      expect(await alerts.invokeMethod<bool>('authorized'), isTrue);
      final key = 'reminders.v1.$id';
      final storage = 'repeat.v1.$id';
      final rules = [
        ReminderRule(),
        ReminderRule()
          ..enabled = true
          ..start = 0
          ..end = 0,
        ReminderRule(),
      ];
      await vault.write(
        key: key,
        value: jsonEncode({'rules': rules, 'seen': []}),
      );
      final now = DateTime.now().toUtc();
      final start = DateTime.utc(
        now.year,
        now.month,
        now.day,
        now.hour,
        now.minute,
      ).add(Duration(minutes: now.second > 40 ? 1 : 0));
      await vault.write(
        key: storage,
        value: jsonEncode({
          'a': RepeatPlan('虚构甲', '', '每周', 'UTC', start, true),
          'b': RepeatPlan(
            '虚构乙',
            '',
            '每月',
            'Asia/Shanghai',
            start.add(const Duration(hours: 8)),
            true,
          ),
        }),
      );
      await t.pumpWidget(const SizedBox.shrink());
      await Future<void>.delayed(start.difference(DateTime.now().toUtc()));
      expect(await repeatSignals(repo, id!), hasLength(1));
      expect(WidgetsBinding.instance.lifecycleState, AppLifecycleState.resumed);
      await t.pumpWidget(
        MaterialApp(home: Scaffold(body: ReminderBell(id, repo))),
      );
      await t.pumpAndSettle();
      await Future<void>.delayed(const Duration(seconds: 6));
      await t.pumpAndSettle();
      final seen = jsonDecode((await vault.read(key: key))!)['seen'];
      expect(seen, [fingerprint('1:repeat:${start.millisecondsSinceEpoch}')]);
      await t.pumpWidget(const SizedBox.shrink());
      await vault.delete(key: storage);
      await vault.delete(key: key);
    }
  });
}

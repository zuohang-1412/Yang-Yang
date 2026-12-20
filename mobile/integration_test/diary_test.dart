import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/family/presentation/roster_screen.dart';

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:yangyang/features/diary_store.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // Let iOS finish publishing its initial accessibility state before the test.
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('日记两次启动', (t) async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    c.listen(identityProvider, (_, _) {});
    final repo = c.read(identityProvider);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    const marker = 'test.diary.703b';
    final previous = await vault.read(key: marker);
    final cold = previous != null;
    if (!cold) {
      final sms = await repo.sendCode(
        Platform.isIOS ? '10000007813' : '10000007814',
      );
      await repo.verify(sms, sms.developmentCode, '禾');
    }
    final owner = (await repo.diaryOwner())!;
    final pref = 'yangyang.development.preference.$owner.personal';
    final before = await vault.read(key: pref);
    final now = DateTime.now();
    final yesterday = DateTime(now.year, now.month, now.day - 1);
    final old = DateTime(
      yesterday.year,
      yesterday.month,
      yesterday.day == 1 ? 3 : 1,
    );
    String title(DateTime d) => '回看 · ${d.toIso8601String().substring(0, 10)}';
    if (!cold) {
      await diaryRows(
        owner,
        append: {
          'author': owner,
          'subject': '自己',
          'body': '旧日散步',
          'time': old.toIso8601String(),
          'backup': false,
          'date': false,
        },
      );
    }
    final prior = await diaryRows(owner);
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
    String digest(Map<String, dynamic> r) => sha256
        .convert(
          utf8.encode(jsonEncode([owner, r['id'], r['time'], r['occurredAt']])),
        )
        .toString();
    final stamp = "${yesterday.toIso8601String().substring(0, 10)} 23:55";
    Future<void> saveEntry() async {
      await tap('保存到本机');
      for (
        int i = 0;
        i < 400 &&
            t
                    .widget<FilledButton>(
                      find.widgetWithText(FilledButton, '保存到本机'),
                    )
                    .onPressed ==
                null;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 100));
      }
      await t.pumpAndSettle();
      expect(find.text('已加密保存在本机'), findsOneWidget);
    }

    if (!cold) {
      await tap('约会');
      await t.enterText(find.byType(TextField).first, '小雨');
      await t.enterText(find.byType(TextField).last, '虚构湖畔初见');
      FocusManager.instance.primaryFocus?.unfocus();
      await tap('补记发生时间');
      for (final invalid in ['2025-02-29 23:55', '9999-12-31 23:55']) {
        await t.enterText(find.byType(TextField).last, invalid);
        await tap('确定');
        expect(find.textContaining('请填写有效时间'), findsOneWidget);
      }
      await t.enterText(find.byType(TextField).last, stamp);
      await tap('确定');
      await saveEntry();
    }
    await tap('今天');
    if (cold) {
      expect(find.text('取消后今天'), findsOneWidget);
    } else {
      expect(find.text('这一天还没有记录'), findsOneWidget);
    }
    expect(find.text('保留的虚构约会'), findsNothing);
    expect(find.text('虚构湖畔初见'), findsNothing);
    await tap('昨天');
    await tap('具体日期');
    await tap(old.day.toString());
    await tap('确定');
    expect(find.text(title(old)), findsOneWidget);
    expect(find.text('旧日散步'), findsOneWidget);
    expect(find.text('虚构湖畔初见'), findsNothing);
    await tap('具体日期');
    await tap(yesterday.day.toString());
    await tap('取消');
    expect(find.text(title(old)), findsOneWidget);
    expect(find.text('旧日散步'), findsOneWidget);
    await tap('今天');
    expect(find.text(title(now)), findsOneWidget);
    expect(find.text('旧日散步'), findsNothing);
    await tap('昨天');
    if (cold) {
      expect(find.text('保留的虚构约会'), findsOneWidget);
      expect(find.text('取消后今天'), findsNothing);
      final saved = prior.singleWhere((r) => r['body'] == '保留的虚构约会');
      expect(digest(saved), await vault.read(key: '$marker.live'));
      await vault.delete(key: '$marker.live');
      debugPrint('LIVE_EVENT_COLD_OK');
      expect(find.text('虚构湖畔重逢'), findsNothing);
      expect(
        prior.any(
          (r) =>
              sha256.convert(utf8.encode("$owner/${r['id']}")).toString() ==
              previous,
        ),
        isFalse,
      );
      final deleted = (await diaryRows(owner, includeTrash: true)).firstWhere(
        (r) =>
            sha256.convert(utf8.encode("$owner/${r['id']}")).toString() ==
            previous,
      );
      expect(
        DateTime.parse(deleted['occurredAt']),
        DateTime(now.year, now.month, now.day - 1, 23, 55),
      );
      expect(deleted['version'], 2);
      expect(
        DateTime.parse(deleted['expiresAt'])
            .difference(DateTime.parse(deleted['trashedAt'])),
        const Duration(days: 30),
      );
      await tap('本机回收站');
      expect(find.textContaining('到期'), findsWidgets);
      await vault.delete(key: marker);
      debugPrint('DIARY_COLD_OK');
      return;
    }
    for (int i = 0; i < 60 && find.text('虚构湖畔初见').evaluate().isEmpty; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    if (!cold) {
      final first = (await diaryRows(owner)).first;
      await t.ensureVisible(find.byKey(ValueKey(first['id'])));
      await t.pumpAndSettle();
      await t.tap(find.byKey(ValueKey(first['id'])));
      await t.pumpAndSettle();
      expect(find.text('保存修改'), findsOneWidget);
      for (final label in ['全部', '昨天', '今天', '具体日期']) {
        expect(
          t
              .widget<TextButton>(find.widgetWithText(TextButton, label))
              .onPressed,
          isNull,
        );
      }
      final field = find.byType(TextField).last;
      await t.tap(field);
      await t.pumpAndSettle();
      await t.enterText(field, '虚构湖畔重逢');
      await t.pumpAndSettle();
      expect(t.widget<TextField>(field).controller!.text, '虚构湖畔重逢');
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle();
      expect(t.widget<TextField>(field).controller!.text, '虚构湖畔重逢');
      await tap('保存修改');
      for (int i = 0; i < 100 && find.text('保存修改').evaluate().isNotEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      final updated = (await diaryRows(owner)).first;
      expect(updated['id'], first['id']);
      expect(updated['time'], first['time']);
      expect(updated['occurredAt'], first['occurredAt']);
      expect(DateUtils.isSameDay(DateTime.parse(first['time']), now), isTrue);
      expect(
        DateTime.parse(first['occurredAt']),
        DateTime(now.year, now.month, now.day - 1, 23, 55),
      );
      expect(find.textContaining('23:55 · 创建于'), findsWidgets);
      expect(updated['version'], 1);
      expect(updated['body'], '虚构湖畔重逢');
      await t.pumpAndSettle();
    }
    expect(find.text('虚构湖畔重逢'), findsWidgets);
    expect(find.textContaining('约会 · 小雨'), findsWidgets);
    final rows = await diaryRows(owner);
    expect(rows.length, prior.length + 1);
    final row = rows.first;
    expect(row['author'], owner);
    expect(row['body'], '虚构湖畔重逢');
    expect(row['backup'], false);
    expect(await vault.read(key: pref), before);
    final fingerprint = sha256
        .convert(utf8.encode("$owner/${row['id']}"))
        .toString();
    {
      await tap('删除记录');
      await tap('取消');
      expect((await diaryRows(owner)).first['id'], row['id']);
      await tap('删除记录');
      await tap('确认删除');
      await t.pumpAndSettle();
      expect((await diaryRows(owner)).length, prior.length);
      Future<void> write(String text, bool cancel) async {
        final body = find.byType(TextField).last;
        await t.ensureVisible(body);
        await t.pumpAndSettle();
        await t.tap(body);
        await t.pumpAndSettle();
        await t.enterText(body, text);
        await t.pumpAndSettle();
        FocusManager.instance.primaryFocus?.unfocus();
        await t.pumpAndSettle();
        await tap('补记发生时间');
        await t.enterText(find.byType(TextField).last, stamp);
        await tap(cancel ? '取消' : '确定');
        expect(t.widget<TextField>(body).controller!.text, text);
        await saveEntry();
      }

      await write('取消后今天', true);
      final normal = (await diaryRows(owner)).first;
      expect(normal['occurredAt'], isNull);
      expect(DateUtils.isSameDay(DateTime.parse(normal['time']), now), isTrue);
      await tap('约会');
      await write('保留的虚构约会', false);
      final live = (await diaryRows(owner)).first;
      expect(live['date'], true);
      expect(
        DateTime.parse(live['occurredAt']),
        DateTime(now.year, now.month, now.day - 1, 23, 55),
      );
      expect(DateUtils.isSameDay(DateTime.parse(live['time']), now), isTrue);
      await vault.write(key: '$marker.live', value: digest(live));
      final client = http.Client();
      addTearDown(client.close);
      final api = ApiClient(Transport(client));
      final sms = await api.sendCode(
        PhoneRequest(phone: Platform.isIOS ? '10000007803' : '10000007804'),
      );
      final author = await api.verifyCode(
        VerifyRequest(
          challengeId: sms.challengeId,
          code: sms.developmentCode,
          nickname: '虚构小雨',
          device: Platform.isIOS ? 'ios' : 'android',
        ),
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
      Future<ContentRow> shared() async =>
          (await api.contentList(author.token)).items
              .firstWhere((r) => r.outgoing && r.asset == 'spring');
      final original = await shared();
      Future<void> grant(String key, String mode) async {
        await api.contentAction(
          ContentAction(
            familyId: original.familyId,
            creator: original.creator,
            recipient: original.recipient,
            key: key,
            mode: mode,
          ),
          author.token,
        );
      }

      await grant('view', 'allow');
      await grant('edit', 'allow');
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: const MaterialApp(home: RosterScreen()),
        ),
      );
      await t.pumpAndSettle();
      await tap('内容权限');
      Future<void> waitFor(String label) async {
        for (int i = 0; i < 100 && find.text(label).evaluate().isEmpty; i++) {
          await t.pump(const Duration(milliseconds: 100));
        }
        expect(find.text(label), findsWidgets);
      }

      await waitFor('修改共同记录');
      await tap('修改共同记录');
      final field = find.byType(TextField).first;
      await t.ensureVisible(field);
      await t.tap(field);
      await t.pumpAndSettle();
      final changed = '虚构同行${original.recordVersion + 1}';
      await t.enterText(field, changed);
      await t.pumpAndSettle();
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle();
      await tap('保存共同记录');
      await waitFor('共同记录 · $changed');
      final after = await shared();
      expect(after.recordVersion, original.recordVersion + 1);
      expect(after.recordText, changed);
      expect(after.creator, original.creator);
      await tap('从我这里移除');
      await tap('确认移除');
      await waitFor('已从我这里移除');
      expect((await shared()).recordText, changed);
      await tap('删除共同记录');
      await tap('确认删除');
      await waitFor('共同记录已移入回收站');
      await waitFor('家庭记录回收站');
      await tap('家庭记录回收站');
      expect(find.textContaining('到期'), findsWidgets);
      await grant('edit', 'deny');
      await grant('view', 'deny');
      debugPrint('FAMILY_EDIT_OK');
      await vault.write(key: marker, value: fingerprint);
    }
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpAndSettle();
    debugPrint('DIARY_MATCH $fingerprint');
    debugPrint('DIARY_SAVE_OK');
  });
}

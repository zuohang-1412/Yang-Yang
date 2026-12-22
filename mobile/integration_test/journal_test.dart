import 'package:uuid/uuid.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/family_space.dart';

import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'accounts.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('从首页写时光日记并单独回看', (t) async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    c.listen(identityProvider, (_, _) {});
    final repo = c.read(identityProvider);
    await testAccount(
      repo,
      Platform.isIOS ? '13900010701' : '13900010702',
      '虚构小禾',
    );
    final owner = (await repo.diaryOwner())!;
    final api = ApiClient(Transport());
    final partner = await testSession(
      api,
      Platform.isIOS ? '13900010703' : '13900010704',
      '小禾',
    );
    if ((await api.myFamilies(partner.token)).items.isEmpty) {
      final invite = await api.invitePartner(
        PartnerRequest(
          yangyangId: owner,
          requestId: const Uuid().v4(),
          intent: 'new_family',
        ),
        partner.token,
      );
      await repo.authenticated(
        (a, t) => a.acceptPartner(
          InvitationAction(invitationId: invite.invitationId),
          t,
        ),
      );
    }
    await api.signOut(partner.token);
    final story = '虚构领证日 ${DateTime.now().microsecondsSinceEpoch}';
    await diaryRows(
      owner,
      append: {
        'author': owner,
        'body': '虚构日常',
        'subject': '自己',
        'time': DateTime.now().toIso8601String(),
        'date': false,
        'backup': false,
      },
    );
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await t.pumpAndSettle();
    Future<void> hit(Finder f) async {
      for (var i = 0; i < 60 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      await Scrollable.ensureVisible(t.element(f.last), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(f.last);
      await t.pumpAndSettle();
    }

    await hit(find.text('私人日记'));
    await hit(find.byType(DropdownButton<String>));
    await hit(find.text('时光日记'));
    await t.enterText(find.byKey(const ValueKey('entryBody')), story);
    FocusManager.instance.primaryFocus?.unfocus();
    await t.pumpAndSettle();
    await hit(find.text('保存到本机'));
    for (var i = 0; i < 60 && find.text('我的时光').evaluate().isEmpty; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.text(story), findsOneWidget);
    expect(find.text('虚构日常'), findsNothing);
    final row = (await diaryRows(owner)).first;
    expect(row['author'], owner);
    expect(row['kind'], '时光日记');
    expect(row['occurredAt'], row['time']);
    expect(row['recipients'], isNull);
    await hit(find.text('只看时光日记'));
    expect(find.text('虚构日常'), findsWidgets);
    await hit(find.text('写日记'));
    await hit(find.byType(DropdownButton<String>));
    await hit(find.text('时光日记'));
    await hit(find.text('选择接收人'));
    await hit(find.textContaining('接收人 · 小禾'));
    await hit(find.text('补记发生时间'));
    await t.enterText(find.byType(TextFormField).last, '2020-05-20 08:30');
    await hit(find.text('确定'));
    await t.enterText(find.byKey(const ValueKey('entryBody')), '补记$story');
    FocusManager.instance.primaryFocus?.unfocus();
    await t.pumpAndSettle();
    await hit(find.text('保存到本机'));
    for (var i = 0; i < 80 && find.text('我的时光').evaluate().isEmpty; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    final saved = (await diaryRows(owner)).first;
    expect(saved['body'], '补记$story');
    expect(saved['author'], owner);
    expect(saved['occurredAt'], startsWith('2020-05-20T08:30'));
    final recipient = (saved['recipients'] as List).single;
    expect(recipient['name'], '小禾');
    expect(saved['journalFamily'], recipient['family']);
    expect(saved['textPending'], isNot(true));
    expect(inFamily(saved, recipient['family']), isTrue);
    expect(inFamily(saved, 'other'), isFalse);
    expect(inFamily(saved, null), isTrue);
    var checks = 0;
    await expectLater(
      diaryRows(
        owner,
        append: {'author': owner, 'body': '过期'},
        appendActive: () => ++checks == 1,
      ),
      throwsStateError,
    );
    expect((await diaryRows(owner)).first['body'], '补记$story');
    expect(await diaryRows('fictional-other-107'), isEmpty);
  });
}

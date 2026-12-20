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

void main() => exercise(false);
void exercise(bool visibility) {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // Let iOS finish publishing its initial accessibility state before the test.
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('成员回看与换号', (t) async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    c.listen(identityProvider, (_, _) {});
    final repo = c.read(identityProvider);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final marker = visibility ? 'test.diary.705' : 'test.diary.704b';
    final previous = await vault.read(key: marker);
    final cold = previous != null;
    late final Future<void> resendReady;
    if (!cold) {
      final sms = await repo.sendCode(
        Platform.isIOS
            ? (visibility ? '10000009613' : '10000009813')
            : (visibility ? '10000009614' : '10000009814'),
      );
      resendReady = Future<void>.delayed(Duration(seconds: sms.retryAfter + 3));
      await repo.verify(sms, sms.developmentCode, '禾');
    }
    final owner = (await repo.diaryOwner())!;
    if (!cold) {
      final client = http.Client();
      addTearDown(client.close);
      final api = ApiClient(Transport(client));
      final sms = await api.sendCode(
        PhoneRequest(
          phone: Platform.isIOS
              ? (visibility ? '10000009603' : '10000009803')
              : (visibility ? '10000009604' : '10000009804'),
        ),
      );
      final author = await api.verifyCode(
        VerifyRequest(
          challengeId: sms.challengeId,
          code: sms.developmentCode,
          nickname: '小禾',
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

    if (!cold) {
      await tap('选择家庭成员');
      await hit(find.textContaining('小禾 ·').first);
      await t.enterText(find.byType(TextField).last, '虚构风筝');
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
    expect(find.text('虚构风筝'), findsOneWidget);
    final row = (await diaryRows(owner)).first;
    if (visibility) {
      expect(row['recipients'], hasLength(1));
      expect(find.textContaining('未发送'), findsWidgets);
      expect((await diaryRows(owner)).last['recipients'], isNull);
    }
    expect(row['author'], owner);
    expect(row['memberKey'], startsWith('member:'));
    if (!cold) {
      await repo.signOut();
      await t.pumpAndSettle();
      expect(find.text('全部对象'), findsNothing);
      expect(find.text('虚构风筝'), findsNothing);
      final other = await repo.sendCode(
        Platform.isIOS
            ? (visibility ? '10000009623' : '10000009823')
            : (visibility ? '10000009624' : '10000009824'),
      );
      await repo.verify(other, other.developmentCode, '阿远');
      expect(await diaryRows((await repo.diaryOwner())!), isEmpty);
      await repo.signOut();
      // 本地模拟短信同号重发间隔为一分钟。
      await resendReady;
      final again = await repo.sendCode(
        Platform.isIOS
            ? (visibility ? '10000009613' : '10000009813')
            : (visibility ? '10000009614' : '10000009814'),
      );
      await repo.verify(again, again.developmentCode, '禾');
      expect((await diaryRows((await repo.diaryOwner())!)).first, row);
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
      expect(find.text('虚构风筝'), findsNothing);
      await vault.delete(key: marker);
    }
    debugPrint('MEMBER_OK cold=$cold');
  });
}

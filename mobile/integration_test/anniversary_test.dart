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
    const marker = 'test.706';
    final previous = await vault.read(key: marker);
    final cold = previous != null;
    late final Future<void> resendReady;
    if (!cold) {
      final sms = await repo.sendCode(
        Platform.isIOS ? '10000009413' : '10000009414',
      );
      resendReady = Future<void>.delayed(Duration(seconds: sms.retryAfter + 3));
      await repo.verify(sms, sms.developmentCode, '禾');
    }
    void checkDates() {
      for (final day in ['2024-02-29', '2025-01-01']) {
        expect(
          find.textContaining('$day · 已过 ${daysSince(day, DateTime.now())} 天'),
          findsOneWidget,
        );
      }
    }

    final owner = (await repo.diaryOwner())!;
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
      for (final item in {'相识日': '2024-02-29', '领证日': '2025-01-01'}.entries) {
        await tap(item.key);
        await t.enterText(find.byType(TextField).first, item.value);
        await tap('保存纪念日');
        await waitFor(() => find.text('已保存到本机').evaluate().isNotEmpty);
      }
    }
    if (!cold) {
      final client = http.Client();
      addTearDown(client.close);
      final api = ApiClient(Transport(client));
      final sms = await api.sendCode(
        PhoneRequest(phone: Platform.isIOS ? '10000009403' : '10000009404'),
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
      final other = await repo.sendCode(
        Platform.isIOS ? '10000009423' : '10000009424',
      );
      await repo.verify(other, other.developmentCode, '阿远');

      expect(await anniversary((await repo.diaryOwner())!, '相识'), isNull);
      await repo.signOut();
      // 本地模拟短信同号重发间隔为一分钟。
      await resendReady;
      final again = await repo.sendCode(
        Platform.isIOS ? '10000009413' : '10000009414',
      );
      await repo.verify(again, again.developmentCode, '禾苗');

      expect(await anniversary(owner, '相识'), '2024-02-29');
      await vault.write(key: marker, value: owner);
    } else {
      expect(previous, owner);
      await vault.delete(key: marker);
    }
    debugPrint('ANNIVERSARY_OK cold=$cold');
  });
}

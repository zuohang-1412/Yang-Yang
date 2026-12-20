import 'package:yangyang/features/family/data/invitation_repository.dart';

import 'package:uuid/uuid.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/assistant.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('本人邀请与撤回', (t) async {
    FlutterSecureStorage.setMockInitialValues({});
    final c = ProviderContainer();
    addTearDown(c.dispose);
    c.listen(identityProvider, (_, _) {});
    final repo = c.read(identityProvider);
    const prefix = String.fromEnvironment('PREFIX');
    Future<String> login(String suffix) async {
      final sms = await repo.sendCode('1000000$prefix$suffix');
      return (await repo.verify(
        sms,
        sms.developmentCode,
        '禾',
      )).profile.yangyangId;
    }

    final id = await login('72');
    await repo.signOut();
    await login('71');
    final invites = InvitationRepository(repo);
    final sent = await invites.send(id, const Uuid().v4());
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: const MaterialApp(home: Scaffold(body: AssistantButton())),
      ),
    );
    Future<Finder> wait(String label) async {
      final f = find.textContaining(label);
      for (int i = 0; i < 80 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(f, findsOneWidget);
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      return f;
    }

    Future<void> tap(String label) async {
      await t.tap(await wait(label));
      await t.pumpAndSettle();
    }

    await tap('我的助手');
    await wait('核对邀请');
    await t.enterText(find.byType(TextField), id);
    await t.testTextInput.receiveAction(TextInputAction.done);
    await tap('核对邀请');
    await tap('查看待回应邀请');
    await wait('待回应 · 禾');
    await invites.withdraw(sent.invitationId);
    await tap('核对邀请');
    await wait('未找到你发出的有效邀请');
    expect((await invites.list()).invites, isEmpty);
    await repo.signOut();
    await wait('账号已切换');
    expect(find.textContaining(id), findsNothing);
  });
}

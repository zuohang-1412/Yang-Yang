import 'package:yangyang/features/family/data/invitation_repository.dart';

import 'package:uuid/uuid.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/family/presentation/invitations_screen.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'accounts.dart';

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
      return (await testAccount(
        repo,
        '1390000$prefix$suffix',
        '禾',
      )).profile.yangyangId;
    }

    final id = await login('72');
    await repo.signOut();
    await login('71');
    final invites = InvitationRepository(repo);
    await invites.send(id, const Uuid().v4());
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: const MaterialApp(home: InvitationsScreen()),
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

    await tap('查看邀请');
    await wait(id);
    await tap('撤回邀请');
    await tap('确认撤回');
    await wait('邀请已撤回');
    expect((await invites.list()).invites, isEmpty);
    expect(find.text('查看邀请'), findsNothing);
    await repo.signOut();
    await t.pumpAndSettle();
    expect(find.textContaining(id), findsNothing);
  });
}

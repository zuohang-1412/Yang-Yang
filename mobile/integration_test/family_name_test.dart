import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/family/presentation/roster_screen.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('同一家两端接续更名', (t) async {
    const owner = String.fromEnvironment('A');
    const admin = String.fromEnvironment('B');
    Future<void> waitFor(String label) async {
      for (var i = 0; i < 40; i++) {
        await t.pump(const Duration(milliseconds: 250));
        if (find.text(label).evaluate().isNotEmpty) {
          await t.pumpAndSettle();
          return;
        }
      }
      fail('未找到$label');
    }

    Future<void> open(String token, String label) async {
      FlutterSecureStorage.setMockInitialValues({
        IdentityRepository.sessionKey: token,
      });
      await t.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          child: const MaterialApp(home: RosterScreen()),
        ),
      );
      await waitFor(label);
    }

    Future<void> press(String label) async {
      final button = find.text(label).first;
      await t.ensureVisible(button);
      await t.pumpAndSettle();
      await t.tap(button);
      await t.pumpAndSettle();
    }

    const ios = bool.fromEnvironment('SECOND');
    await open(ios ? admin : owner, '修改小家名称');
    expect(find.textContaining(ios ? '向阳小家' : '我们的小家'), findsWidgets);
    await press('修改小家名称');
    final name = ios ? '晴天小家' : '向阳小家';
    await t.enterText(find.byType(TextFormField), name);
    await t.pumpAndSettle();
    await press('保存名称');
    await waitFor('修改小家名称');
    expect(find.textContaining(name), findsWidgets);
    await open(ios ? owner : admin, '修改小家名称');
    expect(find.textContaining(name), findsWidgets);
  });
}

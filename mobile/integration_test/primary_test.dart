import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/identity/presentation/primary_screen.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('主要代管移交需各方同意', (t) async {
    Future<void> open(String token) async {
      await t.pumpWidget(const SizedBox.shrink());
      FlutterSecureStorage.setMockInitialValues({
        IdentityRepository.sessionKey: token,
      });
      await t.pumpWidget(
        const ProviderScope(child: MaterialApp(home: PrimaryScreen())),
      );
      await t.pumpAndSettle();
    }

    Future<void> wait(String label) async {
      for (
        var i = 0;
        i < 60 && find.textContaining(label).evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 200));
      }
      expect(find.textContaining(label), findsOneWidget);
    }

    Future<void> tap(String label) async {
      await wait(label);
      await t.ensureVisible(find.text(label));
      await t.tap(find.text(label));
      await t.pumpAndSettle();
    }

    await open(const String.fromEnvironment('A'));
    await tap('确认并发起移交');
    await wait('等待各方');
    await open(const String.fromEnvironment('B'));
    await tap('同意移交');
    await wait('已提交');
    await open(const String.fromEnvironment('G'));
    await tap('同意移交');
    await wait('已提交');
    await open(const String.fromEnvironment('KID'));
    await tap('同意移交');
    await wait('交接完成');
    await open(const String.fromEnvironment('B'));
    await wait('申请档案保护');
  });
}

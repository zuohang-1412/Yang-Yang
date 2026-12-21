import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/family/presentation/roster_screen.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('本人退出与管理员移除', (t) async {
    Future<void> open(String token) async {
      await t.pumpWidget(const SizedBox.shrink());
      FlutterSecureStorage.setMockInitialValues({
        IdentityRepository.sessionKey: token,
      });
      await t.pumpWidget(
        const ProviderScope(child: MaterialApp(home: RosterScreen())),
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
      expect(find.textContaining(label), findsWidgets);
    }

    Future<void> tap(String label) async {
      await wait(label);
      await t.ensureVisible(find.text(label));
      await t.tap(find.text(label));
      await t.pumpAndSettle();
    }

    await open(const String.fromEnvironment('X'));
    await tap('退出家庭');
    await wait('请先迁出');
    await tap('确认退出');
    await wait('目前没有可管理或退出');
    await open(const String.fromEnvironment('A'));
    await wait('请先解除');
    await tap('移除成员');
    await wait('旧授权不恢复');
    await tap('确认');
    await wait('请先解除');
    expect(find.text('移除成员'), findsNothing);
    await open(const String.fromEnvironment('B'));
    await wait('目前没有可管理或退出');
  });
}

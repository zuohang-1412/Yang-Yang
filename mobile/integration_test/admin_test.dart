import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/family/presentation/roster_screen.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('委托后切换到管理员，再取消并核对权限', (t) async {
    const owner = String.fromEnvironment('OWNER');
    const admin = String.fromEnvironment('ADMIN');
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

    await open(owner, '指定管理员');
    await press('指定管理员');
    await press('确认');
    await waitFor('取消委托');
    await open(admin, '邀请长辈');
    expect(find.text('指定管理员'), findsNothing);
    expect(find.text('移除成员'), findsOneWidget);
    await open(owner, '取消委托');
    await press('取消委托');
    await press('确认');
    await waitFor('指定管理员');
    await open(admin, '目前没有可管理的家庭。');
    expect(find.text('邀请长辈'), findsNothing);
  });
}

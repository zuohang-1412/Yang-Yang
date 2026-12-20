import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/family/presentation/roster_screen.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('单项查看与撤销', (t) async {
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
        'yangyang.development.session': token,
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

    Future<void> showAs(String token, String label) async {
      await open(token, '内容权限');
      await press('内容权限');
      await waitFor(label);
    }

    await showAs(owner, '允许查看');
    await press('允许查看');
    await waitFor('撤销查看');
    await showAs(admin, '使用查看');
    for (final label in ['下载', '导出', '转交', '分享', '互动', '代记', '编辑']) {
      expect(find.text('使用$label'), findsNothing);
    }
    await press('使用查看');
    await waitFor('预览 · 春游');
    await showAs(owner, '撤销查看');
    await press('撤销查看');
    await waitFor('已撤销');
    await showAs(admin, '允许查看');
    expect(find.text('使用查看'), findsNothing);
  });
}

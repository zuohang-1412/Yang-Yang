import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/main.dart' as client;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('取消、复核失败后仍可用原手机号恢复', (t) async {
    FlutterSecureStorage.setMockInitialValues({});
    client.main();
    await t.pumpAndSettle();
    Future<void> tap(String label) async {
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle();
      final f = find.text(label);
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await tap('找回本人账号');
    await tap('取消找回');
    await tap('找回本人账号');
    await tap('改用本人复核');
    const id = String.fromEnvironment('YY_ID');
    await t.enterText(find.byType(TextField).first, id);
    await t.enterText(find.byType(TextField).last, '000000000000000000000000');
    await tap('确认恢复并退出其他设备');
    expect(find.textContaining('核验未通过'), findsOneWidget);
    await tap('改用原手机号');
    await t.enterText(
      find.byType(TextField).last,
      const String.fromEnvironment('YY_PHONE'),
    );
    await tap('获取模拟短信');
    await tap('填入模拟短信验证码');
    await tap('确认恢复并退出其他设备');
    expect(find.text('欢迎回来，小禾'), findsOneWidget);
    await t.tap(find.byTooltip('个人空间'));
    await t.pumpAndSettle();
    expect(find.text(id), findsOneWidget);
    await tap('退出此设备');
  });
}

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/main.dart' as client;

import 'accounts.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('错误密码不能进入账号，重新输入正确密码可登录', (t) async {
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

    const id = String.fromEnvironment('YY_ID');
    expect(find.text('找回本人账号'), findsNothing);
    await t.enterText(
      find.byType(TextField).first,
      const String.fromEnvironment('YY_PHONE'),
    );
    await t.enterText(find.byType(TextField).last, 'incorrect-password');
    await tap('登录');
    expect(find.text('手机号或密码不正确'), findsOneWidget);
    expect(await const FlutterSecureStorage().readAll(), isEmpty);
    await t.enterText(find.byType(TextField).last, testPassword);
    await tap('登录');
    expect(find.textContaining('，小禾'), findsOneWidget);
    await t.tap(find.byTooltip('个人空间'));
    await t.pumpAndSettle();
    expect(find.text(id), findsOneWidget);
    await tap('退出此设备');
    await tap('确认退出');
  });
}

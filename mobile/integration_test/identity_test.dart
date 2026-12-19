import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/main.dart' as client;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('模拟验证码注册、设备会话恢复和退出', (tester) async {
    const phone = String.fromEnvironment('YY_PHONE');
    const returning = bool.fromEnvironment('YY_RETURNING');
    const hold = int.fromEnvironment('YY_SCREEN_SECONDS');
    expect(phone, matches(r'^1000000[0-9]{4}$'));

    Future<void> tap(Finder finder) async {
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle(const Duration(milliseconds: 250));
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
      await tester.tap(finder.hitTestable());
      await tester.pumpAndSettle();
    }

    Future<void> capture(String name) async {
      if (hold > 0) {
        debugPrint('YY_SCREEN_$name');
        await tester.pump(Duration(seconds: hold));
      }
    }

    client.main();
    await tester.pumpAndSettle();
    await tap(find.text('进入秧秧'));
    if (find.text('退出此设备').evaluate().isNotEmpty) {
      await tap(find.text('退出此设备'));
    }
    expect(find.text('手机号登录或注册'), findsOneWidget);
    await capture('PHONE');
    await tester.enterText(find.byType(TextField).first, phone);
    await tap(find.text('获取验证码'));
    await tap(find.textContaining('填入模拟验证码'));
    if (!returning) {
      await tester.enterText(find.byType(TextField).last, '小禾');
    }
    await tap(find.text('验证并进入'));
    expect(find.text(returning ? '欢迎回来，小禾' : '你好，小禾'), findsOneWidget);
    final id = tester.widget<SelectableText>(find.byType(SelectableText)).data!;
    expect(id, matches(r'^YY[0-9]{10}$'));
    debugPrint('YY_TEST_PROFILE=$id');
    await capture('PROFILE');

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tap(find.text('进入秧秧'));
    expect(find.text('欢迎回来，小禾'), findsOneWidget);
    expect(find.text(id), findsOneWidget);
    await tap(find.text('退出此设备'));
    expect(find.text('手机号登录或注册'), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tap(find.text('进入秧秧'));
    expect(find.text('手机号登录或注册'), findsOneWidget);
  });
}

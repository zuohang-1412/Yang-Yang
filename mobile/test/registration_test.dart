import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/main.dart' as client;

void main() {
  testWidgets('自动进入登录页，校验号码后不返回启动页', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    client.main();
    await tester.pumpAndSettle();
    expect(find.text('手机号登录或注册'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, '123');
    await tester.ensureVisible(find.text('获取验证码'));
    await tester.tap(find.text('获取验证码'));
    await tester.pumpAndSettle();
    expect(find.text('请输入 11 位测试手机号'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('进入秧秧'), findsNothing);
  });
}

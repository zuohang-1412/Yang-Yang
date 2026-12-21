import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/main.dart' as client;

void main() {
  testWidgets('手机号和密码必填，注册需要昵称和一致的密码', (t) async {
    FlutterSecureStorage.setMockInitialValues({});
    client.main();
    await t.pumpAndSettle();
    Future<void> tap(String label) async {
      await t.ensureVisible(find.text(label));
      await t.pumpAndSettle();
      await t.tap(find.text(label));
      await t.pumpAndSettle();
    }

    expect(find.text('手机号登录'), findsOneWidget);
    expect(find.textContaining('验证码'), findsNothing);
    expect(find.byType(TextField), findsNWidgets(2));
    expect(
      t.widget<TextField>(find.byType(TextField).last).obscureText,
      isTrue,
    );
    await t.enterText(find.byType(TextField).first, '123');
    await tap('登录');
    expect(find.text('请输入正确的 11 位手机号'), findsOneWidget);
    await t.enterText(find.byType(TextField).first, '13900000001');
    await tap('登录');
    expect(find.text('请输入密码'), findsOneWidget);
    expect(
      t.getCenter(find.text('请输入密码')).dy,
      lessThan(t.getCenter(find.text('登录')).dy),
    );
    await tap('注册新账号');
    await t.enterText(find.byType(TextField).at(1), 'fictional-test-1');
    await t.enterText(find.byType(TextField).at(2), 'fictional-test-2');
    await t.enterText(find.byType(TextField).last, '禾');
    await tap('注册并登录');
    expect(find.text('两次输入的密码不一致'), findsOneWidget);
    await tap('返回登录');
    expect(
      t.widget<TextField>(find.byType(TextField).last).controller!.text,
      isEmpty,
    );
    expect(await const FlutterSecureStorage().readAll(), isEmpty);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('进入秧秧'), findsNothing);
  });
}

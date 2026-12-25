import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/main.dart' as app;

import 'accounts.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('家长登录后从原档案绑定本人手机，复核后孩子登录并恢复会话', (t) async {
    const fixture = String.fromEnvironment('YY_FIXTURE');
    const other = String.fromEnvironment('YY_OTHER_CHILD');
    expect(fixture, matches(r'^[0-9]{4}$'));
    const phone = '1390001$fixture';
    Future<void> settle() async {
      await t.pump(const Duration(milliseconds: 400));
      await t.pumpAndSettle();
    }

    Future<void> tap(Finder f) async {
      FocusManager.instance.primaryFocus?.unfocus();
      await settle();
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f.hitTestable());
      await settle();
    }

    Future<void> logout() async {
      await tap(find.byTooltip('个人空间'));
      await tap(find.text('退出此设备'));
      await tap(find.text('确认退出'));
      expect(find.text('手机号登录'), findsOneWidget);
    }

    Future<void> login(String number, String password) async {
      await t.enterText(find.byType(TextField).first, number);
      await t.enterText(find.byType(TextField).at(1), password);
      await tap(find.text('登录'));
    }

    Future<void> fill(String name, String value) async {
      final f = find.byKey(ValueKey(name));
      await t.ensureVisible(f);
      await t.enterText(f, value);
      await t.pumpAndSettle();
    }

    Future<void> checkGrowth() async {
      await tap(find.text('本家成长代记'));
      expect(find.textContaining('豆豆 · 代管中'), findsOneWidget);
      expect(find.textContaining('  共读'), findsOneWidget);
      await tap(find.byType(BackButton));
    }

    app.main();
    await settle();
    if (find.byTooltip('个人空间').evaluate().isNotEmpty) await logout();
    expect(find.text('手机号登录'), findsOneWidget);
    expect(find.textContaining('孩子开通'), findsNothing);
    expect(find.textContaining('ID 登录'), findsNothing);
    await login('1390000$fixture', 'fictional-wrong');
    expect(find.text('手机号或密码不正确'), findsOneWidget);
    await login('1390000$fixture', 'fictional-test-$fixture');
    expect(find.textContaining('，小禾'), findsOneWidget);
    await tap(find.text('孩子的档案'));
    await checkGrowth();
    await tap(find.text('绑定账号或沿用档案'));
    await tap(find.text('为原档案绑定本人账号'));
    await tap(find.textContaining('绑定本人手机号'));
    await fill('档案昵称', '豆豆');
    await tap(find.text('核对原档案'));
    await tap(find.text('同意绑定并设置密码'));
    expect(find.text('请输入正确的 11 位手机号'), findsOneWidget);
    await fill('本人手机号', phone);
    await fill('设置密码（至少 10 位）', testPassword);
    await fill('再次输入密码', testPassword);
    await tap(find.text('同意绑定并设置密码'));
    final confirm = find.textContaining('确认绑定 YY');
    final target = t.widget<Text>(confirm).data!.split(' ').last;
    final client = http.Client();
    addTearDown(client.close);
    final api = ApiClient(Transport(client));
    await expectLater(
      api.login(
        PasswordLogin(
          phone: phone,
          password: testPassword,
          device: Platform.isIOS ? 'ios' : 'android',
        ),
      ),
      throwsA(isA<ApiFailure>().having((e) => e.code, 'code', 'invalid_login')),
    );
    await tap(confirm);
    expect(find.text('已绑定，沿用原档案'), findsOneWidget);
    expect(find.textContaining('绑定本人手机号'), findsNothing);
    await tap(find.byType(BackButton));
    await checkGrowth();
    await tap(find.byType(BackButton));
    await logout();
    await login(phone, testPassword);
    expect(find.textContaining('，豆豆'), findsOneWidget);
    await t.pumpWidget(const SizedBox.shrink());
    app.main();
    await settle();
    expect(find.textContaining('，豆豆'), findsOneWidget);
    await tap(find.byTooltip('个人空间'));
    expect(find.text(target), findsOneWidget);
    await tap(find.text('退出此设备'));
    await tap(find.text('确认退出'));
    expect(find.text('手机号登录'), findsOneWidget);
    if (other.isNotEmpty) {
      await login('1390001$other', testPassword);
      expect(find.textContaining('，豆豆'), findsOneWidget);
      await tap(find.byTooltip('个人空间'));
      expect(find.text(target), findsNothing);
      await tap(find.text('退出此设备'));
      await tap(find.text('确认退出'));
      expect(find.text('手机号登录'), findsOneWidget);
    }
  });
}

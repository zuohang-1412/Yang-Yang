import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'accounts.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('新设备审批、退出重登与本机恢复', (t) async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    c.listen(identityProvider, (_, _) {});
    final repo = c.read(identityProvider);
    final phone =
        '139${DateTime.now().microsecondsSinceEpoch.toString().substring(8)}';
    await repo.register(phone, testPassword, '虚构小禾');
    final fresh = await repo.authenticated(
      (a, _) => a.login(
        PasswordLogin(
          phone: phone,
          password: testPassword,
          device: Platform.isIOS ? 'android' : 'ios',
        ),
      ),
    );
    Future<DeviceBoard> status() =>
        repo.authenticated((a, _) => a.deviceBoard(fresh.token));
    final pending = (await status()).here;
    expect(pending.trusted, isFalse);
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await t.pumpAndSettle();
    Future<void> tap(Finder f) async {
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle(const Duration(milliseconds: 250));
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await tap(find.byTooltip('个人空间'));
    await tap(find.text('我的设备'));
    await tap(find.textContaining(pending.code));
    expect(find.textContaining('不解锁私密备份'), findsOneWidget);
    await tap(find.text('取消'));
    expect((await status()).here.trusted, isFalse);
    for (final password in ['fictional-wrong', testPassword]) {
      await tap(find.textContaining(pending.code));
      await t.enterText(find.byType(TextField).last, password);
      await tap(find.text('验证并开通'));
      expect((await status()).here.trusted, password == testPassword);
      if (password != testPassword) await tap(find.byTooltip('刷新设备'));
    }
    expect(find.text('已开通设备同步'), findsOneWidget);
    await tap(find.text('撤销访问'));
    expect(find.textContaining('已保存的副本不能远程收回'), findsOneWidget);
    await tap(find.text('取消'));
    expect((await status()).here.trusted, isTrue);
    await tap(find.text('撤销访问'));
    await t.enterText(find.byType(TextField).last, testPassword);
    await tap(find.text('确认撤销'));
    expect(find.text('已撤销设备访问'), findsOneWidget);
    expect(find.text('撤销访问'), findsNothing);
    await expectLater(status(), throwsA(isA<ApiFailure>()));
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    await tap(find.text('退出此设备'));
    await tap(find.text('确认退出'));
    await t.enterText(find.byType(TextField).first, phone);
    await t.enterText(find.byType(TextField).at(1), testPassword);
    await tap(find.text('登录'));
    await tap(find.byTooltip('个人空间'));
    await tap(find.text('我的设备'));
    expect(find.textContaining('本机识别码'), findsOneWidget);
    await tap(find.text('恢复本机同步'));
    await tap(find.text('取消'));
    expect(
      (await repo.authenticated((a, t) => a.deviceBoard(t))).here.trusted,
      isFalse,
    );
    await tap(find.text('恢复本机同步'));
    await t.enterText(find.byType(TextField).last, testPassword);
    await tap(find.text('验证并开通'));
    expect(find.text('本机已获准同步'), findsOneWidget);
    await repo.signOut();
  });
}

import 'dart:async';

import 'package:yangyang/api/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/account_storage.dart';

import 'package:yangyang/main.dart' as app;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('独立社区身份', (t) async {
    const fixture = int.fromEnvironment('YY_FIXTURE');
    expect(serverRecordsEnabled, isTrue);
    expect(fixture, inInclusiveRange(1000, 9997));
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    Future<void> settle() async {
      await t.pump(const Duration(milliseconds: 220));
      await t.pumpAndSettle();
    }

    Future<void> tap(Finder f) async {
      FocusManager.instance.primaryFocus?.unfocus();
      await settle();
      expect(
        f,
        findsOneWidget,
        reason: t
            .widgetList<Text>(find.byType(Text))
            .map((e) => e.data)
            .join(','),
      );
      await t.ensureVisible(f);
      await settle();
      final chip = find.ancestor(of: f, matching: find.byType(ChoiceChip));
      final target = chip.evaluate().isEmpty ? f : chip;
      await Scrollable.ensureVisible(t.element(target), alignment: 0.5);
      await settle();
      await t.tap(target);
      await settle();
    }

    Future<void> login(int n) async {
      await t.enterText(find.byType(TextField).first, '1390000$n');
      await t.enterText(find.byType(TextField).at(1), 'fictional-test-$n');
      await tap(find.text('登录'));
      expect(find.byTooltip('个人空间'), findsOneWidget);
    }

    Future<void> trust(int n) async {
      final owner = (await accountStorage.diaryOwner())!;
      await accountStorage.authenticatedOwner(owner, (api, token) async {
        final devices = await api.deviceBoard(token);
        if (!devices.here.trusted) {
          expect(devices.canRecover, isTrue);
          final approved = await api.approveDevice(
            DeviceApproval(
              password: 'fictional-test-$n',
              recover: true,
              code: devices.here.code,
            ),
            token,
          );
          expect(approved.trusted, isTrue);
        }
      });
    }

    const phase = int.fromEnvironment('PHASE');
    expect(Uri.parse(Transport.origin).host, '127.0.0.1');
    app.main();
    await settle();
    Future<void> click(String label) => tap(find.text(label));
    Future<void> back() async {
      await t.binding.handlePopRoute();
      await settle();
    }

    Future<void> logout() async {
      await click('退出此设备');
      await click('确认退出');
    }

    Future<void> checkFamily() async {
      final owner = (await accountStorage.diaryOwner())!;
      final profile = await accountStorage.authenticatedOwner(
        owner,
        (api, t) => api.myProfile(t),
      );
      expect(profile.nickname, '家庭远山');
      expect(profile.avatar, 'dou');
      expect((await accountStorage.localProfile(owner)).bio, '家庭私密简介');
    }

    String checkPreview(String alias, String intro, String portrait) {
      expect(find.text('公开资料预览'), findsOneWidget);
      expect(find.text(alias), findsOneWidget);
      expect(find.text(intro), findsOneWidget);
      expect(
        t
            .widgetList<Icon>(find.byType(Icon))
            .any((icon) => icon.semanticLabel == portrait),
        isTrue,
      );
      expect(find.textContaining('家庭远山'), findsNothing);
      expect(find.textContaining('家庭私密简介'), findsNothing);
      expect(find.textContaining('秧秧 ID'), findsNothing);
      return t.widget<Text>(find.textContaining('cm_')).data!;
    }

    for (
      int i = 0;
      i < 60 &&
          find.text('手机号登录').evaluate().isEmpty &&
          find.text('我的').evaluate().isEmpty;
      i++
    ) {
      await t.pump(const Duration(milliseconds: 200));
    }
    if (phase == 1) {
      if (find.text('手机号登录').evaluate().isEmpty) {
        await click('我的');
        await logout();
      }
      await login(fixture);
      await trust(fixture);
      await click('我的');
      await click('社区身份');
      expect(find.textContaining('尚未设置'), findsOneWidget);
      for (final label in ['晚风', '听雨', '松树', '喜欢散步', '保存并预览', '重试保存']) {
        await click(label);
      }
      final key = checkPreview('晚风听雨', '喜欢散步', '松树');
      await back();
      await click('编辑资料');
      await click('更换头像');
      await tap(find.byTooltip('豆豆'));
      await t.enterText(find.byType(TextField).first, '家庭远山');
      await t.enterText(find.byType(TextField).at(1), '家庭私密简介');
      await click('保存');
      await checkFamily();
      await click('社区身份');
      await click('预览已保存资料');
      expect(checkPreview('晚风听雨', '喜欢散步', '松树'), key);
      for (final label in ['继续编辑', '晨星', '无', '花朵', '记录四季', '保存并预览']) {
        await click(label);
      }
      expect(checkPreview('晨星', '记录四季', '花朵'), key);
      await checkFamily();
    } else {
      expect(phase, 2);
      await click('我的');
      await checkFamily();
      await click('社区身份');
      await click('预览已保存资料');
      checkPreview('晨星', '记录四季', '花朵');
      await back();
      final owner = (await accountStorage.diaryOwner())!;
      final pause = Completer<void>(), ready = Completer<void>();
      final pending = accountStorage.authenticatedOwner(owner, (
        api,
        token,
      ) async {
        final value = await api.communityPreview(token);
        ready.complete();
        await pause.future;
        return value;
      });
      await ready.future;
      await logout();
      await login(fixture + 1);
      await trust(fixture + 1);
      final rejected = expectLater(pending, throwsA(isA<ApiFailure>()));
      pause.complete();
      await rejected;
      await click('我的');
      await click('社区身份');
      expect(find.textContaining('尚未设置'), findsOneWidget);
      expect(find.text('预览已保存资料'), findsNothing);
      await back();
      await logout();
    }
  });
}

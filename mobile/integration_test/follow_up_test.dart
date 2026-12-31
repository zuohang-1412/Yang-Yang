import 'dart:convert';

import 'package:yangyang/features/identity/presentation/follow_up_page.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'package:yangyang/api/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/account_storage.dart';

import 'package:yangyang/main.dart' as app;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('好物追评', (t) async {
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
      await click('好物追评');
      Future<void> enter(int index, String text) async {
        final f = find.byType(TextField).at(index);
        await t.ensureVisible(f);
        await t.enterText(f, text);
        await settle();
      }

      Future<void> details(
        String date,
        String body,
        String relation, {
        bool first = false,
      }) async {
        await enter(first ? 4 : 0, date);
        await enter(first ? 5 : 1, body);
        await click(relation);
        await click('继续观察');
      }

      for (final row in [
        ['A', '小', '旧'],
        ['B', '大', '旧'],
        ['A', '小', '新'],
      ]) {
        final inputs = ['童车', ...row];
        for (int i = 0; i < 4; i++) {
          await enter(i, inputs[i]);
        }
        await details(
          '2023-08-31',
          '虚构家庭孩子 /private/file 订单123',
          '自购',
          first: true,
        );
        await click('核对记录');
        await click('确认保存');
      }
      await tap(find.text('半年追评').first);
      await details('2024-02-28', '车轮顺畅', '借测');
      await click('核对记录');
      expect(find.textContaining('尚未满'), findsOneWidget);
      await enter(0, '2024-02-29');
      await click('核对记录');
      await click('确认保存');
      for (final cancel in [true, false]) {
        await tap(find.text('单次使用').first);
        await details('2024-03-01', '路面颠簸', '赠送');
        await click('4 分');
        await click('核对记录');
        if (cancel) {
          await click('取消');
          expect(find.textContaining('路面颠簸'), findsNothing);
          continue;
        }
        beforeReviewWrite = () {
          beforeReviewWrite = null;
          throw StateError('模拟写失败');
        };
        await click('确认保存');
        expect(find.textContaining('未确认保存'), findsOneWidget);
        afterReviewWrite = () {
          afterReviewWrite = null;
          throw StateError('模拟丢回执');
        };
        await click('确认保存');
      }
      final owner = (await accountStorage.diaryOwner())!;
      Future<String> read(bool draft) => accountStorage.reviewData(
        owner,
        IdentityRepository.sessionRevision.value,
        () => true,
        draft: draft,
      );
      final before = await read(false);
      expect(jsonDecode(before), hasLength(5));
      await tap(find.text('另建草稿').first);
      await click('确认另存');
      expect(await read(false), before);
      expect(jsonDecode(await read(true)), {
        '商品': '童车',
        '型号': 'A',
        '规格': '小',
        '记录': [
          {'阶段': '首购', '利益': '自购', '感受': '继续观察'},
          {'阶段': '半年追评', '利益': '借测', '感受': '继续观察'},
          {'阶段': '单次使用', '利益': '赠送', '感受': '继续观察', '评分': 4},
        ],
      });
    } else {
      expect(phase, 2);
      await click('我的');
      await click('好物追评');
      expect(find.textContaining('虚构家庭孩子'), findsNWidgets(3));
      expect(find.textContaining('车轮顺畅'), findsOneWidget);
      expect(find.textContaining('路面颠簸'), findsOneWidget);
      expect(find.textContaining('童车 · A · 小\n'), findsOneWidget);
      await back();
      await logout();
      await login(fixture + 1);
      await trust(fixture + 1);
      await click('我的');
      await click('好物追评');
      expect(find.text('暂无草稿'), findsOneWidget);
      expect(find.textContaining('童车'), findsNothing);
    }
  });
}

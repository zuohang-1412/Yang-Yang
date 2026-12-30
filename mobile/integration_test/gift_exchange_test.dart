import 'dart:io';

import 'package:yangyang/features/ledger.dart';

import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/yangyang_app.dart';

import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Link extends Transport {
  bool offline = false, lose = false, shorten = false;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) throw const ApiFailure('network');
    final result = await super.send(method, path, body: body, token: token);
    if (path.endsWith('/gift-exchange')) {
      if (lose && body?['action'] == 'book') {
        lose = false;
        throw const ApiFailure('network');
      }
      if (shorten) {
        result['expiresAt'] = DateTime.now()
            .add(const Duration(seconds: 1))
            .toIso8601String();
      }
    }
    return result;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('礼金与往来', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = _Link();
    addTearDown(link.close);

    const cold = bool.fromEnvironment('READ_BACK');
    final n =
        const int.fromEnvironment('FIXTURE', defaultValue: 0) +
        (Platform.isIOS ? 9821 : 9811);
    final repo = IdentityRepository(ApiClient(link), vault);
    Future<void> hit(String label) async {
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
      await t.pump(const Duration(milliseconds: 400));
      final f = find.text(label);
      for (var i = 0; i < 60 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(f, findsWidgets, reason: label);
      await Scrollable.ensureVisible(t.element(f.last), alignment: 0.5);
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
      await t.tap(f.last);
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
    }

    Future<void> see(String text) async {
      for (
        var i = 0;
        i < 100 && find.textContaining(text).evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.textContaining(text), findsWidgets, reason: text);
    }

    Future<void> open(int actor, {bool resume = false}) async {
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
      final c = ProviderContainer(
        overrides: [identityProvider.overrideWithValue(repo)],
      );
      addTearDown(c.dispose);
      if (!resume) await repo.login('1390000$actor', 'fictional-test-$actor');
      await t.pumpWidget(
        UncontrolledProviderScope(container: c, child: const YangYangApp()),
      );
      await see('按人选择首页');
      await hit('全部待办');
    }

    Future<void> share() async {
      await hit('准备交班');
      await hit('礼金共享');
      await hit('核对礼金权限');
    }

    Future<void> fill(String name, String v) async {
      final f = find
          .byWidgetPredicate(
            (w) => w is TextField && w.decoration?.labelText == name,
          )
          .last;
      await Scrollable.ensureVisible(t.element(f), alignment: 0.5);
      await t.enterText(f, v);
      await t.pumpAndSettle();
    }

    await open(n, resume: cold);
    final owner = (await repo.diaryOwner())!;
    if (!cold) {
      for (final id in ['甲', '乙']) {
        await repo.ledger(
          owner,
          Posting(
            id,
            '日常',
            '卡',
            '支出',
            100,
            20201201,
            ['私密人', '私密项目', '', '私密标签'],
            '',
            private: false,
          ),
        );
      }
    }
    if (!cold) {
      await repo.ledger(
        owner,
        Posting('私', '日常', '个人卡', '支出', 700, 20201201, ['', '', '', ''], ''),
      );
      await repo.ledger(
        owner,
        Posting('私礼', '日常', '个人卡', '礼金关联', 0, 20201201, [
          '丙',
          '私人成员',
          '婚礼',
          '个人备注',
        ], '私'),
      );
      await repo.ledger(
        owner,
        Posting('私收', '日常', '个人卡', '收到回礼', 900, 20201202, [], '私'),
      );
    }
    final personal = await repo.ledger(owner);
    expect(personal.balance('日常', '个人卡'), 200);
    expect(personal.accounts('日常', family: true), {'卡'});
    expect(
      personal
          .find('日常', '', null, 1, [], family: true)
          .where((r) => r.private),
      isEmpty,
    );
    await hit('登记家庭消费');
    await hit('多账本与账户');
    await hit(cold ? '家庭 · 卡 ¥-0.50' : '家庭 · 卡 ¥-2.00');
    await hit('礼金与往来');
    if (cold) {
      await hit('选择这笔支出');
      await see('已收回礼');
      expect((await repo.ledger(owner)).balance('日常', '卡'), -50);
      return;
    }
    for (final id in ['甲', '乙']) {
      final f = find.text('选择这笔支出').at(id == '甲' ? 0 : 1);
      await Scrollable.ensureVisible(t.element(f), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
      await fill('来往人编号', id);
      await fill('姓名', '小林');
      await fill('场合', id == '甲' ? '生日' : '婚礼');
      await fill('关系备注', '同学$id');
      await hit('关联原支出');
      await see('已保存到本机');
    }
    await hit('选择这笔支出');
    await fill('回礼日期 YYYYMMDD', '20301231');
    await hit('回礼提醒');
    await t.pump(const Duration(seconds: 1));
    expect((await repo.ledger(owner)).balance('日常', '卡'), -200);
    await hit('选择这笔支出');
    await see('未入账');
    await fill('回礼日期 YYYYMMDD', '20201231');
    await fill('实收回礼（元）', '1.50');
    await hit('收到回礼');
    await t.pump(const Duration(seconds: 1));
    expect((await repo.ledger(owner)).balance('日常', '卡'), -50);
    await open(n);
    await share();
    await see('同学乙');
    expect(find.textContaining('个人备注'), findsNothing);
    expect(find.text('分享账本金额'), findsNWidgets(2));
    await repo.hideAmounts(owner, true);
    await see('本机已遮挡');
    expect(find.textContaining('同学乙'), findsNothing);
    await repo.hideAmounts(owner, false);
    await hit('核对礼金权限');
    link.lose = true;
    await hit('分享账本金额');
    await see('未确认');
    await hit('核对礼金权限');
    await see('撤销账本金额');
    await open(n + 2);
    await share();
    await see('实收 ¥1.50');
    final peer = (await repo.diaryOwner())!;
    expect((await repo.ledger(peer)).books, isEmpty);
    await expectLater(repo.ledger(owner), throwsA(isA<ApiFailure>()));
    expect(find.textContaining('同学乙'), findsNothing);
    expect(find.textContaining('私密'), findsNothing);
    link.offline = true;
    await t.pump(const Duration(seconds: 3));
    link.offline = false;
    expect(find.textContaining('实收 ¥1.50'), findsNothing);
    await open(n);
    await share();
    await hit('撤销账本金额');
    await hit('分享关系备注');
    await open(n + 2);
    await share();
    await see('同学乙');
    expect(find.textContaining('实收 ¥1.50'), findsNothing);
    link.shorten = true;
    await hit('核对礼金权限');
    await t.pump(const Duration(seconds: 2));
    expect(find.textContaining('同学乙'), findsNothing);
    link.shorten = false;
    await open(n);
    await share();
    await hit('撤销关系备注');
    await open(n + 2);
    await share();
    await see('暂无礼金授权');
    await open(n);
  });
}

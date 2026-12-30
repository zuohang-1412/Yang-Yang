import 'accounts.dart';

import 'dart:io';

import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Repo extends IdentityRepository {
  _Repo(super.api, super.vault);
  bool lose = false;
  bool corrupt = const bool.fromEnvironment('READ_BACK');
  int writes = 0;
  @override
  Future<String?> readStrollers(String owner, int revision) async {
    final stored = await super.readStrollers(owner, revision);
    if (corrupt) {
      corrupt = false;
      return '[{"broken":';
    }
    return stored;
  }

  @override
  Future<void> writeStrollers(
    String owner,
    int revision,
    String raw, {
    required String? expected,
  }) async {
    writes++;
    await super.writeStrollers(owner, revision, raw, expected: expected);
    if (lose) {
      lose = false;
      throw StateError('receipt');
    }
  }
}

class _Link extends Transport {
  bool offline = false;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) {
    if (offline) throw const ApiFailure('network');
    return super.send(method, path, body: body, token: token);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('婴儿车使用评价', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = _Link();
    addTearDown(link.close);
    final c = ProviderContainer(
      overrides: [
        identityProvider.overrideWithValue(_Repo(ApiClient(link), vault)),
      ],
    );
    addTearDown(c.dispose);
    final repo = c.read(identityProvider) as _Repo;
    Future<void> hit(String label) async {
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle();
      await t.pump(const Duration(milliseconds: 400));
      final f = find.text(label);
      for (var i = 0; i < 240 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(f, findsWidgets, reason: label);
      await Scrollable.ensureVisible(t.element(f.last), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(f.last);
      await t.pumpAndSettle();
    }

    const fixture = String.fromEnvironment('FIXTURE', defaultValue: '0');
    final base = Platform.isAndroid
        ? '13900355${fixture}1'
        : '13900355${fixture}2';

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

    Future<void> open(int? account) async {
      if (account != null) {
        await t.pumpWidget(const SizedBox.shrink());
        await t.pumpAndSettle();
        await repo.signOut();
        await testAccount(repo, '$base$account', '小树');
      }
      link.offline = true;
      await t.pumpWidget(
        UncontrolledProviderScope(container: c, child: const YangYangApp()),
      );
      await t.pumpAndSettle();

      link.offline = false;
      await hit('重新连接');
      await hit('待办');

      await hit('按位置找物品');
      await see('登记物品');
      await hit('汇总补货建议');
      await hit('整理成人清单');
      await hit('婴儿车使用评价');
      if (account == null) {
        await see('无法读取原记录');
        expect(find.text('保存评价'), findsNothing);
        expect(repo.writes, 0);
        await hit('重新读取评价');
      }
      await see('保存评价');
    }

    Future<void> input(String label, String value) async {
      final f = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == label,
      );
      await Scrollable.ensureVisible(t.element(f), alignment: 0.5);
      await t.pumpAndSettle();
      await t.enterText(f, value);
      await t.pumpAndSettle();
    }

    const cold = bool.fromEnvironment('READ_BACK');
    await open(cold ? null : 0);
    final owner = (await repo.diaryOwner())!;

    if (!cold) {
      await input('品牌与型号', '虚构甲');
      await input('规格', '小');
      await input('出行方式', '公交');
      await input('折叠体验', '双手收起');
      await input('候选来源', '候选摘录');
      await input('利益关系', '借测');
      await input('本家实测感受', '转弯方便');
      await input('持有天数', '30');
      await input('实际使用（分钟）', '61');
      await input('车重（kg）', '5.0101');
      await hit('保存评价');
      await see('整数和小数');
      await input('车重（kg）', '5.010');
      repo.lose = true;
      await hit('保存评价');
      await see('保存未确认');
      await hit('保存评价');
      await see('5.01 kg');
      await see('1 小时 1 分');
      for (final (model, size) in [('虚构甲', '大'), ('虚构乙', '小')]) {
        await input('品牌与型号', model);
        await input('规格', size);
        await hit('保存评价');
        await see('编辑 $model · $size');
      }
      await hit('编辑 虚构甲 · 大');
      await input('实际使用（分钟）', '0');
      await input('出行方式', '步行');
      await hit('更新评价');
    }
    for (final v in [
      '编辑 虚构甲 · 小',
      '编辑 虚构甲 · 大',
      '编辑 虚构乙 · 小',
      '公交',
      '步行',
      '双手收起',
      '5.01 kg',
      '1 小时 1 分',
      '30 天',
      '0 小时 0 分',
      '候选摘录',
      '借测',
      '转弯方便',
    ]) {
      await see(v);
      expect(find.text(v), findsOneWidget);
    }
    await see('未记录');
    if (cold) {
      await open(1);
      expect(find.textContaining('虚构甲'), findsNothing);
      expect(find.text('转弯方便'), findsNothing);
      await expectLater(
        repo.readStrollers(owner, IdentityRepository.sessionRevision.value),
        throwsA(anything),
      );
      await expectLater(
        repo.writeStrollers(
          owner,
          IdentityRepository.sessionRevision.value,
          '[]',
          expected: null,
        ),
        throwsA(anything),
      );
      await open(0);
      await see('转弯方便');
    }
  });
}

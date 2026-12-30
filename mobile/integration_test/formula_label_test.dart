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
  Future<String?> readFormulaLabels(String owner, int revision) async {
    final stored = await super.readFormulaLabels(owner, revision);
    if (corrupt) {
      corrupt = false;
      return '[{"broken":';
    }
    return stored;
  }

  @override
  Future<void> writeFormulaLabels(
    String owner,
    int revision,
    String raw, {
    required String? expected,
  }) async {
    writes++;
    await super.writeFormulaLabels(owner, revision, raw, expected: expected);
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
  testWidgets('奶粉信息卡', (t) async {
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
        ? '13900356${fixture}1'
        : '13900356${fixture}2';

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
      await hit('奶粉信息卡');
      if (account == null) {
        await see('无法读取原记录');
        expect(find.text('保存信息卡'), findsNothing);
        expect(repo.writes, 0);
        await hit('重新读取信息卡');
      }
      await see('保存信息卡');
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

    const first = '编辑 虚构甲 · 东区 · 样品 · 版一';
    const second = '编辑 虚构甲 · 西区 · 样品 · 版一';
    const source = '原始出处（包装位置或原文链接）';
    if (!cold) {
      for (final (region, version) in [
        ('东区', '版一'),
        ('西区', '版一'),
        ('东区', '版二'),
      ]) {
        await input('品牌', '虚构甲');
        await input('销售地区', region);
        await input('产品标签原文', '样品');
        await input('标签版本', version);
        await input('适用阶段原文', '模拟$region$version');
        if (region == '东区') await input(source, '样罐$version');
        if (version == '版二') await input('资料冲突（无则留空）', '虚构标示不同');
        repo.lose = region == '西区';
        await hit('保存信息卡');
        if (region == '西区') {
          await see('保存未确认');
          await hit('保存信息卡');
        }
        await see('已保存到本机');
      }
      await input('品牌', '未保存');
      await hit(first);
      await see('请先保存或放弃');
      expect(find.text('未保存'), findsOneWidget);
      await hit('放弃输入');
      await hit(first);
      await hit(second);
      await input(source, '临时出处');
      for (final target in [first, second]) {
        await hit(target);
        await see('请先保存或放弃');
        expect(find.text('临时出处'), findsOneWidget);
      }
      await hit('取消编辑');
      for (final (label, value) in [
        ('销售地区', '南区'),
        ('产品标签原文', '另一样品'),
        ('标签版本', '版三'),
        ('适用阶段原文', '新阶段'),
        (source, '新出处'),
      ]) {
        await hit('我已逐项核对原始出处');
        await see('本人已核对');
        await hit(first);
        await input(label, value);
        await hit('更新信息卡');
        await see('待核对');
        expect(find.text('本人已核对'), findsNothing);
        await hit(
          '编辑 虚构甲 · ${label == '销售地区' ? value : '东区'} · ${label == '产品标签原文' ? value : '样品'} · ${label == '标签版本' ? value : '版一'}',
        );
        await input(
          label,
          {
            '销售地区': '东区',
            '产品标签原文': '样品',
            '标签版本': '版一',
            '适用阶段原文': '模拟东区版一',
            source: '样罐版一',
          }[label]!,
        );
        await hit('更新信息卡');
        await see(first);
      }
      await hit('我已逐项核对原始出处');
    }
    for (final (title, status, stage, origin) in [
      (first, '本人已核对', '模拟东区版一', '样罐版一'),
      (second, '草稿 · 缺资料', '模拟西区版一', '待补'),
      ('编辑 虚构甲 · 东区 · 样品 · 版二', '草稿 · 资料冲突', '模拟东区版二', '样罐版二'),
    ]) {
      await see(title);
      final card = find
          .ancestor(of: find.text(title), matching: find.byType(Card))
          .first;
      for (final value in [status, '适用阶段原文 · $stage', '$source · $origin']) {
        expect(
          find.descendant(of: card, matching: find.text(value)),
          findsOneWidget,
        );
      }
    }
    if (cold) {
      await open(1);
      expect(find.textContaining('虚构甲'), findsNothing);
      expect(find.textContaining('虚构标示不同'), findsNothing);
      await expectLater(
        repo.readFormulaLabels(owner, IdentityRepository.sessionRevision.value),
        throwsA(anything),
      );
      await expectLater(
        repo.writeFormulaLabels(
          owner,
          IdentityRepository.sessionRevision.value,
          '[]',
          expected: null,
        ),
        throwsA(anything),
      );
      await open(0);
      await see('虚构标示不同');
    }
  });
}

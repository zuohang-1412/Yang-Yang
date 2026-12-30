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
  @override
  Future<void> writeShortlist(
    String owner,
    int revision,
    String raw, {
    required String? expected,
  }) async {
    await super.writeShortlist(owner, revision, raw, expected: expected);
    if (lose) {
      lose = false;
      throw StateError('receipt');
    }
  }
}

class _Link extends Transport {
  List<String> members = [];
  int roster = 1;
  bool offline = false;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) {
    if (offline) throw const ApiFailure('network');
    if (path == '/v1/families' && members.isNotEmpty) {
      return Future.value({
        'items': [
          {
            'familyId': 'fixture',
            'name': '家',
            'members': [
              for (final id in members)
                {
                  'profile': {'yangyangId': id, 'nickname': '禾'},
                  'relation': 'partner',
                },
            ],
            'rosterVersion': roster,
            'children': [],
          },
        ],
      });
    }
    return super.send(method, path, body: body, token: token);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('家庭候选清单', (t) async {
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
    final repo = c.read(identityProvider);
    Future<void> hit(String label) async {
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle();
      await t.pump(const Duration(milliseconds: 400));
      final f = label.startsWith('记已购 ')
          ? find.byKey(ValueKey(label))
          : find.text(label);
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
        ? '13900349${fixture}1'
        : '13900349${fixture}2';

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
      await hit('家庭候选清单');
      await see('保存候选');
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
      for (final (kind, note, size) in [
        ('商品链接', 'https://shop.invalid/private', 'M'),
        ('图文经验', '虚构配图摘录', 'L'),
        ('手记', '虚构手记', 'S'),
      ]) {
        await hit(kind);
        await input('来源内容', note);
        await input('品名', '袜子');
        await input('型号', 'A');
        await input('尺码', size);
        if (size == 'M') {
          await input('每包件数', '0');
          await hit('保存候选');
          await see('请核对来源');
        }
        await input('每包件数', '3');
        await input('整包价', '10');
        await input('提醒价', '9');
        await hit('保存候选');
        await see('袜子 · A · $size');
      }
      await see('单价 3.33');
      await hit('选择 M');
      await input('新整包价', '9');
      (repo as _Repo).lose = true;
      await hit('更新报价');
      await see('操作未确认');
      await hit('更新报价');
      await see('已记录新报价');
      await hit('刷新清单');
      await see('降价已达标');
      await hit('选择 M');
      await hit('确认提醒');
      await see('已确认提醒');
      await input('新整包价', '9');
      await hit('更新报价');
      await see('报价已核对');
      expect(find.textContaining('降价已达标'), findsNothing);
      await hit('保留复购');
      await see('复购 · 袜子');
      await hit('外部下单');
      await see('请自行前往原渠道');
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is SelectableText && w.data == 'https://shop.invalid/private',
        ),
        findsOneWidget,
      );
      return;
    }
    await see('复购 · 袜子');
    await see('单价 3.00');
    await see('单价 3.33');
    await open(1);
    final peer = (await repo.diaryOwner())!;
    link.members = [owner, peer];
    await see('暂无候选');
    await open(0);
    await hit('选择 M');
    await input('家人 ID', peer);
    await hit('分享所选');
    await hit('取消分享');
    await hit('分享所选');
    await hit('确认分享');
    await see('已共享规格与报价');
    await open(1);
    await input('家人 ID', owner);
    await hit('查看家人候选');
    await see('单价 3.00');
    expect(find.textContaining('private'), findsNothing);
    link.offline = true;
    await hit('查看家人候选');
    await see('操作未确认');
    expect(find.textContaining('单价'), findsNothing);
    link.offline = false;
    await open(0);
    await input('家人 ID', peer);
    await hit('撤销分享');
    await see('已撤销分享');
    await open(1);
    expect(await repo.sharedOffer(peer, owner), isNull);
    await open(0);
    await input('家人 ID', peer);
    await hit('选择 M');
    await hit('分享所选');
    await hit('确认分享');
    await see('已共享规格与报价');
    await open(1);
    await input('家人 ID', owner);
    await hit('查看家人候选');
    await see('单价 3.00');
    link.roster++;
    await hit('查看家人候选');
    await see('暂无共享候选');
    link.members = [peer];
    await hit('查看家人候选');
    await see('操作未确认');
  });
}

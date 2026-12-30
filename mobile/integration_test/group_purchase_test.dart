import 'package:yangyang/features/group_purchase.dart';
import 'package:yangyang/features/ledger.dart';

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
  Future<String?> groupPurchase(
    String owner,
    String peer,
    String code, {
    GroupPurchase? publish,
    bool revoke = false,
  }) async {
    final result = await super.groupPurchase(
      owner,
      peer,
      code,
      publish: publish,
      revoke: revoke,
    );
    if (lose && publish != null) {
      lose = false;
      throw StateError('receipt');
    }
    return result;
  }
}

class _Link extends Transport {
  List<String> members = [];
  int roster = 1;
  int actor = 0;
  int homes = 2;
  bool sameHome = false;
  bool offline = false;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) {
    if (offline) throw const ApiFailure('network');
    if (members.length > actor &&
        (path == '/v1/rosters' || path == '/v1/families')) {
      final self = members[actor];
      final ids = [
        'bridge',
        if (homes > 1) 'home${sameHome ? 0 : actor}',
        if (homes > 2) 'extra',
      ];
      return Future.value({
        'items': [
          for (final family in ids)
            {
              'familyId': family,
              'name': family,
              'rosterVersion': roster,
              if (path == '/v1/rosters') ...{
                'founder': true,
                'canRename': true,
                'grantsName': false,
                'people': [
                  for (final id in family == 'bridge' ? members : [self])
                    {
                      'ref': 'ref$id',
                      'name': '禾',
                      'mine': id == self,
                      'child': false,
                      'candidate': false,
                      'removable': false,
                    },
                ],
              } else ...{
                'members': [
                  for (final id in family == 'bridge' ? members : [self])
                    {
                      'profile': {'yangyangId': id, 'nickname': '禾'},
                      'relation': id == self
                          ? 'me'
                          : members.indexOf(id) == 2
                          ? 'elder'
                          : 'partner',
                    },
                ],
                'children': [],
              },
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
  testWidgets('合购分配', (t) async {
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
      final f = label.startsWith('选择 ')
          ? find.textContaining(label)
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
        ? '13900350${fixture}1'
        : '13900350${fixture}2';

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
      link.actor = account ?? 0;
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
      await hit('合购分配');
      await see('刷新实付');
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
    final code = purchaseCode('paid');
    Future<void> verifyLedger(String owner) async {
      final book = await repo.ledger(owner);
      expect(book.find('私账', '卡', null, 1, []).length, 1);
      expect(book.balance('私账', '卡'), -9000);
      expect(book.budget('私账', '卡', 202612).$1, 9000);
    }

    if (!cold) {
      await open(1);
      final peer = (await repo.diaryOwner())!;
      await open(0);
      final owner = (await repo.diaryOwner())!;
      link.members = [owner, peer];
      for (final id in ['paid', 'secret']) {
        await repo.ledger(
          owner,
          Posting(
            id,
            id == 'paid' ? '私账' : '别的账',
            '卡',
            '支出',
            id == 'paid' ? 9000 : 777,
            20261201,
            ['私人备注', '', '', ''],
            '',
          ),
        );
      }
      await hit('刷新实付');
      await see('选择 90.00');
      await hit('选择 90.00');
      await input('对方秧秧 ID', peer);
      await input('总片数', '60');
      await input('我家片数', '60');
      await hit('预览份额');
      await see('正整数片');
      await input('我家片数', '40');
      await hit('预览份额');
      await see('承担 60.00');
      (repo as _Repo).lose = true;
      await hit('确认分配');
      await see('操作未确认');
      await hit('确认分配');
      await see('将分配码');
      await Future.wait(
        List.generate(
          3,
          (_) => repo.groupPurchase(
            owner,
            peer,
            code,
            publish: GroupPurchase(9000, 60, 40),
          ),
        ),
      );
      await expectLater(
        repo.groupPurchase(
          owner,
          peer,
          code,
          publish: GroupPurchase(9000, 60, 30),
        ),
        throwsStateError,
      );
      await verifyLedger(owner);
      return;
    }
    await open(null);
    final owner = (await repo.diaryOwner())!;
    await verifyLedger(owner);
    await open(1);
    final peer = (await repo.diaryOwner())!;
    link.members = [owner, peer];
    Future<void> read() async {
      await input('对方秧秧 ID', owner);
      await input('收到的分配码', code);
      await hit('查看分配');
    }

    await read();
    await see('20 片待还 30.00');
    expect(await repo.groupPurchase(peer, owner, code), '[9000,60,40]');
    expect((await repo.ledger(peer)).purchaseExpenses, isEmpty);
    expect(find.textContaining('私人备注'), findsNothing);
    link.offline = true;
    await hit('查看分配');
    await see('操作未确认');
    expect(find.textContaining('待还 30.00'), findsNothing);
    link.offline = false;
    await open(2);
    link.members.add((await repo.diaryOwner())!);
    await read();
    await see('暂无有效分配');
    await open(1);
    await read();
    await see('20 片待还 30.00');
    link.members = ['other', peer];
    await hit('查看分配');
    await see('操作未确认');
    expect(find.textContaining('待还 30.00'), findsNothing);
    link.members = [owner, peer];
    link.homes = 1;
    await hit('查看分配');
    await see('操作未确认');
    link.homes = 3;
    await expectLater(repo.groupPurchase(peer, owner, code), throwsStateError);
    link.homes = 2;
    link.sameHome = true;
    await expectLater(repo.groupPurchase(peer, owner, code), throwsStateError);
    link.sameHome = false;
    link.roster++;
    await hit('查看分配');
    await see('暂无有效分配');
    link.roster--;
    await open(0);
    await hit('选择 90.00');
    await hit('撤销此单分配');
    await see('原实付保留');
    await verifyLedger(owner);
    await open(1);
    await read();
    await see('暂无有效分配');
    // The remaining journal mutation checks use the repository directly.
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpAndSettle();
    Future<void> switchUser(int account) async {
      link.actor = account;
      await repo.signOut();
      await testAccount(repo, '$base$account', '小树');
    }

    for (final value in [8100, 0]) {
      await switchUser(0);
      final book = await repo.ledger(owner);
      await repo.groupPurchase(
        owner,
        peer,
        code,
        publish: GroupPurchase(9000, 60, 40),
      );
      final changed = await repo.ledger(
        owner,
        book.preview('change$value', '私账', '卡', owner, '更正', {
          'paid': value,
        }).order,
      );
      await switchUser(1);
      expect(await repo.groupPurchase(peer, owner, code), isNull);
      await switchUser(0);
      await repo.ledger(
        owner,
        changed.preview('restore$value', '私账', '卡', owner, '恢复', {
          'paid': 9000,
        }).order,
      );
      await switchUser(1);
      expect(await repo.groupPurchase(peer, owner, code), isNull);
    }
    await switchUser(0);
    await repo.groupPurchase(
      owner,
      peer,
      code,
      publish: GroupPurchase(9000, 60, 40),
    );
    await repo.ledger(
      owner,
      Posting('gift', '私账', '卡', '礼金关联', 0, 20261201, [
        '甲',
        '禾',
        '婚礼',
        '同学',
      ], 'paid'),
    );
    await expectLater(
      repo.groupPurchase(
        owner,
        peer,
        code,
        publish: GroupPurchase(9000, 60, 40),
      ),
      throwsStateError,
    );
    await switchUser(1);
    expect(await repo.groupPurchase(peer, owner, code), isNull);
  });
}

import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/expenses.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/features/ledger.dart';

import 'accounts.dart';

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
  testWidgets('登记家庭消费 · 储蓄信封与冷启', (t) async {
    await Future<void>.delayed(const Duration(seconds: 2));
    expect(Uri.parse(Transport.origin).port, 18333);
    const cold = bool.fromEnvironment('READ_BACK');
    final link = _Link();
    addTearDown(link.close);
    final repo = IdentityRepository(
      ApiClient(link),
      const FlutterSecureStorage(
        iOptions: IOSOptions(
          accessibility: KeychainAccessibility.unlocked_this_device,
        ),
      ),
    );
    final phone = Platform.isAndroid ? '13900033351' : '13900033352';
    if (!cold) {
      await testAccount(repo, phone, '禾');
    }
    final owner = (await repo.diaryOwner())!;
    link.offline = cold;
    Future<void> hit(String s) async {
      final matches = find.text(s);
      for (int i = 0; i < 100 && matches.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(matches, findsWidgets);
      final f = matches.last;
      await Scrollable.ensureVisible(t.element(f), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    Future<void> open(String who) async {
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: Expenses(key: ValueKey(who), repo: repo, owner: who),
            ),
          ),
        ),
      );
      await hit('登记家庭消费');
      await hit('多账本与账户');
      for (int i = 0; i < 100 && find.text('家庭合计').evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
    }

    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    Future<void> fill(String name, String v) async {
      final f = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == name,
      );
      await t.ensureVisible(f);
      await t.enterText(f, v);
      await t.pumpAndSettle();
    }

    final other = Platform.isAndroid ? '13900033353' : '13900033354';
    if (!cold) {
      await repo.ledger(
        owner,
        Posting(
          'inc',
          '日常',
          '卡',
          '收入',
          1000,
          20261201,
          ['', '', '', ''],
          '',
          private: false,
        ),
      );
      await repo.ledger(
        owner,
        Posting('priv', '隐私本', '秘密', '收入', 999, 20261201, ['', '', '', ''], ''),
      );
      final l = await repo.ledger(owner);
      await repo.ledger(
        owner,
        l.order('due', '周期支出', '日常', '卡', 20261201, 100, 1),
      );
    }
    await open(owner);
    await hit('家庭 · 卡 ¥10.00');
    await hit('周期收支与分期');
    await fill('预计截止日 YYYYMMDD', '20261231');
    await hit('储蓄与预算信封');
    Future<void> press(String op) async {
      await hit(op);
      await t.pump(const Duration(seconds: 1));
      await t.pumpAndSettle();
    }

    if (!cold) {
      await fill('信封用途', '旅行');
      await fill('分配或储蓄总额（元）', '8');
      await press('分配');
      expect(find.textContaining('收入待分配 ¥2.00'), findsOneWidget);
      await fill('信封用途', '衣');
      await press('分配');
      expect(find.text('超过待分配收入'), findsWidgets);
      await fill('储蓄期数', '2');
      await fill('分配或储蓄总额（元）', '2');
      final before = (await repo.ledger(owner)).encode();
      await press('试算储蓄');
      await press('取消试算');
      expect((await repo.ledger(owner)).encode(), before);
      await press('试算储蓄');
      await press('确认预留');
      expect(find.text('可安排 ¥6.00'), findsOneWidget);
      await press('结转');
      await press('结转');
      expect(find.text('没有可结转余额'), findsWidgets);
    }
    await fill('预计截止日 YYYYMMDD', '20270101');
    expect(find.text('可安排 ¥5.00'), findsOneWidget);
    expect(find.textContaining('秘密'), findsNothing);
    if (!cold) return;
    link.offline = false;
    await t.pumpWidget(const SizedBox.shrink());
    await testAccount(repo, other, '远');
    final peer = (await repo.diaryOwner())!;
    link.members = [owner, peer];
    await testAccount(repo, phone, '禾');
    await open(owner);
    await hit('共同存钱目标');
    await fill('家庭成员秧秧 ID', peer);
    await fill('目标或贡献金额（元）', '10');
    await press('设目标');
    await fill('目标或贡献金额（元）', '12');
    await press('设目标');
    await press('授权进度');
    await t.pumpWidget(const SizedBox.shrink());
    await testAccount(repo, other, '远');
    await expectLater(repo.ledger(owner), throwsA(isA<ApiFailure>()));
    final read = (await repo.savingsProgress(peer, owner))!;
    expect(read.total, 0);
    expect(read.contribute, false);
    await expectLater(
      repo.savingsProgress(
        peer,
        owner,
        action: '贡献',
        version: read.version,
        cents: 1,
      ),
      throwsStateError,
    );
    await testAccount(repo, phone, '禾');
    await repo.savingsProgress(
      owner,
      peer,
      action: '允许贡献',
      version: read.version,
    );
    await testAccount(repo, other, '远');
    await open(peer);
    await hit('共同存钱目标');
    await fill('家庭成员秧秧 ID', owner);
    await press('读取');
    await fill('目标或贡献金额（元）', '3');
    await press('贡献');
    expect(find.textContaining('已存 ¥3.00 / ¥12.00'), findsOneWidget);
    expect(find.textContaining('日常'), findsNothing);
    final current = (await repo.savingsProgress(peer, owner))!;
    link.offline = true;
    await t.pump(const Duration(seconds: 5));
    await t.pump(const Duration(seconds: 1));
    expect(find.textContaining('已存 ¥'), findsNothing);
    link.offline = false;
    await t.pumpWidget(const SizedBox.shrink());
    await testAccount(repo, phone, '禾');
    await repo.savingsProgress(
      owner,
      peer,
      action: '撤权',
      version: current.version,
    );
    await testAccount(repo, other, '远');
    expect(await repo.savingsProgress(peer, owner), isNull);
    await expectLater(
      repo.savingsProgress(
        peer,
        owner,
        action: '贡献',
        version: current.version,
        cents: 1,
      ),
      throwsStateError,
    );
  });
}

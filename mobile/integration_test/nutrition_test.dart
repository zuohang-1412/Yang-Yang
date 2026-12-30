import 'package:yangyang/features/diary_store.dart';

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
  testWidgets('饮食与营养日记', (t) async {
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
        identityProvider.overrideWithValue(
          IdentityRepository(ApiClient(link), vault),
        ),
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
        ? '13900344${fixture}1'
        : '13900344${fixture}2';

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
      await hit('饮食与营养日记');
      await see('记录本次饮食');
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
      await hit('记录本次饮食');
      final data = ['豆腐汤', '137', '291', '谷物密标', '虚构出处照片私密标记', '186'];
      for (var i = 0; i < data.length; i++) {
        await input(nutritionLabels[i], data[i]);
      }
      await hit('实测');
      afterNutritionWrite = () {
        throw StateError('lost');
      };
      addTearDown(() {
        afterNutritionWrite = null;
      });
      await hit('确认本次摄入');
      await see('按原内容重试');
      expect(find.text('取消草稿'), findsNothing);
      afterNutritionWrite = null;
      await hit('确认本次摄入');
      await see('已确认 1 餐');
      await hit('复制上次饮食');
      await input(nutritionLabels[1], '221');
      await see('已确认 1 餐');
      await hit('取消草稿');
      await see('豆腐汤 · 137 克 · 实测');
      await hit('复制上次饮食');
      await input(nutritionLabels[1], '155');
      await hit('确认本次摄入');
    }
    await see('已确认 2 餐');
    await see('豆腐汤 · 155 克 · 估算');
    await see('豆腐汤 · 137 克 · 实测');
    if (cold) {
      await open(1);
      final peer = (await repo.diaryOwner())!;
      link.members = [owner, peer];
      await see('已确认 0 餐');
      expect(find.text('复制上次饮食'), findsNothing);
      await open(0);
      const label = '家庭成员秧秧 ID';
      await input(label, peer);
      await hit('仅共享「豆腐汤」');
      await see('已共享菜名');
      await open(1);
      await input(label, owner);
      await hit('查看对方共享菜名');
      await see('家人共享 · 豆腐汤');
      expect(await repo.sharedDish(peer, owner), '豆腐汤');
      for (final marker in [
        '谷物密标',
        '虚构出处',
        '137 克',
        '155 克',
        '291 毫升',
        '186 千卡',
        '照片私密标记',
      ]) {
        expect(find.textContaining(marker), findsNothing);
      }
      await expectLater(repo.sharedDish(peer, '非家人'), throwsStateError);
      await expectLater(repo.sharedDish(owner, peer), throwsA(anything));
      link.offline = true;
      await expectLater(
        repo.sharedDish(peer, owner),
        throwsA(isA<ApiFailure>()),
      );
      link.offline = false;
      await hit('记录本次饮食');
      link.roster++;
      await hit('取消草稿');
      expect(find.textContaining('家人共享 ·'), findsNothing);
      link.roster--;
      await hit('查看对方共享菜名');
      await see('家人共享 · 豆腐汤');
      await hit('记录本次饮食');
      link.roster++;
      final own = ['小米粥', '50', '0', '早餐', '虚构乙', ''];
      for (var i = 0; i < own.length - 1; i++) {
        await input(nutritionLabels[i], own[i]);
      }
      await hit('确认本次摄入');
      await see('小米粥 · 50 克 · 估算');
      expect(find.textContaining('家人共享 ·'), findsNothing);
      expect(await repo.sharedDish(peer, owner), isNull);
      link.roster--;
      await open(0);
      await input(label, peer);
      await hit('撤销共享');
      await see('已撤销共享');
      await open(1);
      await input(label, owner);
      await hit('查看对方共享菜名');
      await see('暂无共享菜名');
      await see('小米粥 · 50 克 · 估算');
      expect(await repo.sharedDish(peer, owner), isNull);
      await open(0);
      await see('已确认 2 餐');
    }
  });
}

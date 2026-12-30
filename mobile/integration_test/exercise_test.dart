import 'dart:convert';

import 'package:crypto/crypto.dart';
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
  testWidgets('运动课程与陪伴', (t) async {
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
        ? '13900346${fixture}1'
        : '13900346${fixture}2';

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
      await hit('运动课程与陪伴');
      await see('保存课程');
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
      await input('课程来源', '虚构私课');
      await hit('保存课程');
      await see('当前课程 · 虚构私课');
      const inviteFields = ['陪练秧秧 ID', '训练开始', '训练结束'];
      for (final label in inviteFields) {
        await input(label, '旧目标');
      }
      await hit('耐力训练');
      await see('未选课程');
      for (final label in inviteFields) {
        final field = t.widget<TextField>(
          find.byWidgetPredicate(
            (w) => w is TextField && w.decoration?.labelText == label,
          ),
        );
        expect(field.controller!.text, isEmpty);
      }
      await input('课程来源', '仅打卡示例');
      await hit('保存课程');
      await see('完成打卡');
      await hit('完成打卡');
      await see('打卡 1 次 · 共 0 步');
      expect(find.text('完成打卡'), findsNothing);
      await hit('开始下一次');
      await see('完成打卡');
      await see('打卡 1 次 · 共 0 步');
      await hit('力量训练');
      await see('当前课程 · 虚构私课');
      await hit('开始计时');
      await see('暂停计时');
      if (const bool.fromEnvironment('SYSTEM_BACKGROUND')) {
        final states = <AppLifecycleState>[];
        final observer = AppLifecycleListener(onStateChange: states.add);
        addTearDown(observer.dispose);
        debugPrint('EXERCISE_BACKGROUND_READY');
        for (var i = 0; i < 300; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          if (states.contains(AppLifecycleState.paused) &&
              states.last == AppLifecycleState.resumed) {
            break;
          }
        }
        expect(states, contains(AppLifecycleState.paused));
        expect(states.last, AppLifecycleState.resumed);
      } else {
        await Future<void>.delayed(const Duration(seconds: 2));
      }
      await hit('暂停计时');
      await see('继续计时');
      expect(find.textContaining(RegExp(r'累计 [1-9][0-9]* 秒')), findsOneWidget);
      await hit('继续计时');
      await hit('暂停计时');
      await input('本组次数', '12');
      await hit('记一组');
      await input('路线', '虚构私路');
      await input('步数', '4321');
      await input('心率', '123');
      afterExerciseWrite = () {
        afterExerciseWrite = null;
        throw StateError('receipt');
      };
      await hit('完成打卡');
      await see('请重试原操作');
      await hit('重试原操作');
    }
    await see('打卡 1 次 · 共 4321 步');
    expect(find.text('完成打卡'), findsNothing);
    await see('虚构私路');
    await see('每组次数 12');
    if (cold) {
      await open(1);
      final peer = (await repo.diaryOwner())!;
      link.members = [owner, peer];
      await see('打卡 0 次');
      await open(0);
      const label = '陪练秧秧 ID';
      await repo.sharedFreeTime(
        owner,
        peer,
        slot: ('2027-01-02 08:00', '2027-01-02 09:00'),
      );
      await repo.sharedDish(owner, peer, publish: '旧餐测试');
      await input(label, peer);
      await input('训练开始', '2027-01-02 10:00');
      await input('训练结束', '2027-01-02 11:00');
      await hit('仅邀请此时段');
      await see('已共享所选时段');
      await hit('仅邀请此时段');
      await see('已共享所选时段');
      const slot = '2027-01-02 10:00 至 2027-01-02 11:00';
      final scope = jsonEncode(['fixture', link.roster, owner, peer]);
      final key = IdentityRepository.sessionKey.replaceFirst(
        RegExp(r'\.session$'),
        '.training.${sha256.convert(utf8.encode(scope))}',
      );
      expect(await vault.read(key: key), slot);
      await open(1);
      await input(label, owner);
      await hit('查看家人训练');
      await see('家人训练 · $slot');
      expect(await repo.trainingInvite(peer, owner), slot);
      expect(
        await repo.sharedFreeTime(peer, owner),
        '2027-01-02 08:00 至 2027-01-02 09:00',
      );
      expect(await repo.sharedDish(peer, owner), '旧餐测试');
      for (final marker in ['虚构私课', '虚构私路', '4321', '123 次/分', '每组次数 12']) {
        expect(find.textContaining(marker), findsNothing);
      }
      await expectLater(repo.trainingInvite(peer, '非家人'), throwsStateError);
      await expectLater(repo.trainingInvite(owner, peer), throwsA(anything));
      link.offline = true;
      await expectLater(
        repo.trainingInvite(peer, owner),
        throwsA(isA<ApiFailure>()),
      );
      link.offline = false;
      await vault.write(key: key, value: '$slot 虚构私路');
      await hit('查看家人训练');
      await see('请填写有效');
      expect(find.textContaining('虚构私路'), findsNothing);
      await vault.write(key: key, value: slot);
      link.roster++;
      await hit('查看家人训练');
      await see('暂无共享训练');
      expect(find.textContaining(slot), findsNothing);
      link.roster--;
      await open(0);
      await input(label, peer);
      await hit('撤销训练');
      await see('已撤销共享');
      await open(1);
      await input(label, owner);
      await hit('查看家人训练');
      await see('暂无共享训练');
      expect(
        await repo.sharedFreeTime(peer, owner),
        '2027-01-02 08:00 至 2027-01-02 09:00',
      );
      expect(await repo.sharedDish(peer, owner), '旧餐测试');
      await open(0);
      await see('打卡 1 次');
    }
  });
}

import 'accounts.dart';

import 'package:crypto/crypto.dart';

import 'package:uuid/uuid.dart';

import 'package:yangyang/api/client.g.dart' hide Archive;
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:yangyang/features/care/presentation/checklist.dart';
import 'package:yangyang/features/care_trends.dart';
import 'package:yangyang/features/child_home.dart';

import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Link extends Transport {
  bool revoked = false;

  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (path.endsWith('/care-checklist')) {
      return {
        'sent': true,
        'version': 1,
        'items': [
          for (int i = 1; i <= 3; i++)
            {
              'key': 'feed:$i',
              'occurred': DateTime.now()
                  .toUtc()
                  .subtract(Duration(minutes: i * 10))
                  .toIso8601String(),
              'detail': '虚构清单 $i',
              'todo': false,
              'selected': true,
            },
        ],
      };
    }
    final result = await super.send(method, path, body: body, token: token);
    if (revoked && path.endsWith('/managed-children')) return {'items': []};
    return result;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('趋势回查、交接隐藏、冷启及撤权', (t) async {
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
      await t.ensureVisible(f.last);
      await t.pumpAndSettle();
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

    const cold = bool.fromEnvironment('READ_BACK');
    const marker = 'trend-session-check';
    if (!cold) {
      await testAccount(repo, const String.fromEnvironment('PHONE'), '虚构小禾');
      await repo.authenticated((api, token) async {
        if ((await api.myGrowth(token)).items.isEmpty) {
          await api.confirmSoloChild(
            ConfirmedChild(
              requestId: const Uuid().v4(),
              nickname: '豆豆',
              parentRole: 'mother',
              guardianConsent: true,
            ),
            token,
          );
        }
      });
    }
    final digest = sha256
        .convert(
          (await vault.read(key: IdentityRepository.sessionKey))!.codeUnits,
        )
        .toString();
    if (cold) {
      expect(await vault.read(key: marker), digest);
    } else {
      await vault.write(key: marker, value: digest);
    }
    final owner = (await repo.diaryOwner())!;
    final children = await repo.letterChildren(
      owner,
      IdentityRepository.sessionRevision.value,
    );
    if (!cold) {
      final target = children.singleWhere((c) => c.label.contains('豆豆')).target;
      await repo.authenticated((api, token) async {
        final now = DateTime.now().toUtc();
        final started = await api.sleepStart(
          SleepRequest(
            target: target,
            occurred: now
                .subtract(const Duration(minutes: 31))
                .toIso8601String(),
            requestId: const Uuid().v4(),
          ),
          token,
        );
        await api.sleepEnd(
          WakeRequest(
            target: target,
            occurred: now
                .subtract(const Duration(minutes: 1))
                .toIso8601String(),
            requestId: const Uuid().v4(),
            sleepId: started.items.single.sleepId,
          ),
          token,
        );
        for (final i in [1, 2, 3]) {
          await api.feedRecord(
            FeedRequest(
              occurred: DateTime.now()
                  .toUtc()
                  .subtract(Duration(minutes: 20 * i))
                  .toIso8601String(),
              amount: 60,
              unit: '毫升',
              note: '',
              feeder: '',
              target: target,
              requestId: const Uuid().v4(),
              decision: 'check',
              candidate: '',
            ),
            token,
          );
        }
      });
    }
    final child = children.singleWhere((c) => c.label.contains('豆豆'));
    await t.pumpWidget(
      MaterialApp(home: ChildHomePage(repo, owner, records: true)),
    );
    await hit(child.label);
    if (!cold) {
      await hit('换尿布与护理');
      await see('仅本人本机');
      await hit('混合');
      await hit('确认更换，不扣库存');
      await see('更换 1 次');
      await t.pageBack();
      await t.pumpAndSettle();
    }
    await hit('照护趋势');
    await see('隐藏作息预测');
    await hit('月');
    await see('手录 · 60.0');
    await hit('睡眠');
    await see('睡眠 · 30 分钟');
    await see('至 ');
    await hit('周');
    await hit('日');
    await hit('尿布');
    await see('尿布 · 1 次');
    final bar = find.byKey(ValueKey('bar${DateTime.now().hour ~/ 4}'));
    await t.ensureVisible(bar);
    await t.pumpAndSettle();
    await t.tap(bar);
    await t.pumpAndSettle();
    await see('混合 · 仅本人本机');
    await see('查看全期');
    await hit('夜奶');
    await hit('睡眠');
    await hit('喂养');
    final nav = t.state<NavigatorState>(find.byType(Navigator).first);
    final now = DateTime.now().toUtc();
    nav.push(
      MaterialPageRoute(
        builder: (_) => Checklist(
          repo,
          CareInvitation(
            grantId: 'sample',
            direction: 'received',
            familyName: '虚构家庭',
            childName: '豆豆',
            senderName: '虚构甲',
            recipientName: '虚构乙',
            invitationTail: '',
            role: 'relative',
            category: 'food',
            access: 'view',
            startsAt: now.subtract(const Duration(hours: 2)).toIso8601String(),
            endsAt: now.add(const Duration(hours: 2)).toIso8601String(),
            status: 'accepted',
            revokedAt: '',
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    await see('接收 ·');
    if (!cold) {
      await see('下次提醒（预估）');
      nav.push(
        MaterialPageRoute(builder: (_) => CareTrends(repo, owner, child)),
      );
      await t.pumpAndSettle();
      await see('隐藏作息预测');
      await hit('隐藏作息预测');
      await t.pump(const Duration(seconds: 1));
      expect(find.textContaining('下次提醒'), findsNothing);
      nav.pop();
      await t.pumpAndSettle();
      await see('接收 ·');
    }
    expect(find.textContaining('下次提醒'), findsNothing);
    expect(find.textContaining('样本不足'), findsNothing);
    nav.pop();
    await t.pumpAndSettle();
    await see('隐藏作息预测');
    expect(await repo.hideForecast(owner), isTrue);
    expect(await repo.hideForecast('virtual-other'), isFalse);
    expect(find.textContaining('下次提醒'), findsNothing);
    await hit('月');
    await see('手录 · 60.0');
    link.revoked = true;
    await see('未能核验权限');
    expect(find.textContaining('手录'), findsNothing);
    if (cold) {
      await repo.signOut();
      await testAccount(
        repo,
        const String.fromEnvironment('SECOND_PHONE'),
        '虚构阿青',
      );
      final other = (await repo.diaryOwner())!;
      expect(other, isNot(owner));
      expect(await repo.hideForecast(other), isFalse);
      expect(await repo.hideForecast(owner), isTrue);
    } else {
      IdentityRepository.sessionRevision.value++;
    }
    await t.pumpAndSettle();
    expect(find.textContaining('手录'), findsNothing);
  });
}

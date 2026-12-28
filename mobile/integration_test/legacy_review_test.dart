import 'package:uuid/uuid.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'accounts.dart';

class _Link extends Transport {
  bool offline = false;

  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) {
      throw const ApiFailure('network');
    }
    return super.send(method, path, body: body, token: token);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('核验申请、补正、异议、申诉和换号', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);

    const fixture = int.fromEnvironment('YY_FIXTURE');
    expect(fixture, inInclusiveRange(1000, 9999));

    final link = _Link();
    addTearDown(link.close);
    final api = ApiClient(link);
    Future<void> hit(String label) async {
      debugPrint('点击 $label');
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle(
        const Duration(milliseconds: 50),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );

      final f = find.text(label);
      for (var i = 0; i < 240 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 50));
      }
      expect(f, findsWidgets, reason: label);
      await Scrollable.ensureVisible(t.element(f.last), alignment: 0.5);
      await t.pumpAndSettle(
        const Duration(milliseconds: 50),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
      await t.tap(f.last);
      await t.pumpAndSettle(
        const Duration(milliseconds: 50),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
    }

    Future<void> see(String text) async {
      for (
        var i = 0;
        i < 200 && find.textContaining(text).evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 50));
      }
      expect(find.textContaining(text), findsWidgets, reason: text);
    }

    FlutterSecureStorage store(String name) => FlutterSecureStorage(
      aOptions: AndroidOptions(storageNamespace: name),
      iOptions: IOSOptions(
        accountName: name,
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );

    final vault = store('drillMe$fixture');

    final originalParent = store('drillParent$fixture');

    final parent = IdentityRepository(api, originalParent);
    final me = IdentityRepository(api, vault);
    const cold = bool.fromEnvironment('READ_BACK');
    if (!cold) {
      final mom = await testAccount(parent, '139000${fixture}3', '小禾');
      await testAccount(me, '139000${fixture}1', '豆豆');
      await me.authenticated(
        (a, t) => a.invitePartner(
          PartnerRequest(
            yangyangId: mom.profile.yangyangId,
            requestId: const Uuid().v4(),
            intent: 'new_family',
          ),
          t,
        ),
      );
      await parent.authenticated((a, t) async {
        final inv = (await a.myInvitations(t)).items.single;
        await a.acceptPartner(
          InvitationAction(invitationId: inv.invitationId),
          t,
        );
      });
    }
    Future<void> mount(IdentityRepository user) async {
      final family = await user.authenticated(
        (a, t) async => (await a.localFamilies(t)).items.single,
      );
      final peer = await user.authenticated(
        (a, t) async => (await a.oralHistory(
          OralRequest(family: family.familyId, action: 'list'),
          t,
        )).peers.single,
      );
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
      await t.pumpWidget(
        ProviderScope(
          overrides: [identityProvider.overrideWithValue(user)],
          child: const YangYangApp(),
        ),
      );
      await t.pumpAndSettle();
      for (
        var i = 0;
        i < 160 && find.byTooltip('个人空间').evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 50));
      }
      await t.tap(find.byTooltip('个人空间'));
      await hit('时光传承');
      await hit('家庭 · ${family.name}');
      await hit('核验演练 · ${peer.name}');
    }

    await mount(me);
    if (!cold) {
      await hit('提交虚构申请');
      await see('请补正');
      await hit('补交模拟证明');
      await see('待人工复核');
      await hit('提出接收人异议');
      await see('已提出异议');
      await hit('申诉并请求复核');
      await see('已申诉');
      await hit('其他申请单独受理');
      await see('尚未申请');
      await hit('提交虚构申请');
      await hit('返回传承申请');
      await see('已申诉');
    } else {
      await see('已复核');
      await hit('申诉并请求复核');
      await see('已申诉');
    }
    link.offline = true;
    await hit('刷新申请进度');
    await see('暂时无法核对');
    expect(find.textContaining('已申诉'), findsNothing);
    link.offline = false;
    await hit('重查申请');
    await see('已申诉');
    await mount(parent);
    await see('尚未申请');
    expect(find.textContaining('已申诉'), findsNothing);
  });
}

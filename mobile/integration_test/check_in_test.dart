import 'accounts.dart';

import 'package:uuid/uuid.dart';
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
  bool offline = false;
  bool drop = false;

  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) throw const ApiFailure('network');
    final result = await super.send(method, path, body: body, token: token);
    if (drop && path.endsWith('/check-in') && body?['action'] == 'send') {
      drop = false;
      throw const ApiFailure('network');
    }
    return result;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('家人页主动报平安、拒权、断网和撤权', (t) async {
    const fixture = int.fromEnvironment('YY_FIXTURE');
    final vault = FlutterSecureStorage(
      aOptions: AndroidOptions(storageNamespace: 'check317$fixture'),
      iOptions: IOSOptions(
        accountName: 'check317$fixture',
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
      final f = find.text(label);
      for (var i = 0; i < 60 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(f, findsWidgets, reason: label);
      await Scrollable.ensureVisible(t.element(f.last), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(f.last);
      await t.pumpAndSettle();
      for (
        var i = 0;
        i < 80 && find.text('正在核对伴侣权限').evaluate().isNotEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 80));
      }
      await t.pumpAndSettle();
    }

    expect(fixture, inInclusiveRange(1000, 9999));
    final suffix = '317$fixture';

    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    final peerLink = Transport();
    addTearDown(peerLink.close);
    final api = ApiClient(peerLink);
    Future<void> start() async {
      await t.pumpWidget(
        UncontrolledProviderScope(container: c, child: const YangYangApp()),
      );
      await t.pumpAndSettle();
    }

    final phone = '139${suffix}1';
    final owner = (await testAccount(repo, phone, '虚构禾')).profile.yangyangId;

    final author = await testSession(api, '139${suffix}2', '虚构小雨');
    if ((await api.myFamilies(author.token)).items.isEmpty) {
      final invitation = await api.invitePartner(
        PartnerRequest(
          yangyangId: owner,
          requestId: const Uuid().v4(),
          intent: 'new_family',
        ),
        author.token,
      );
      await repo.authenticated(
        (a, t) => a.acceptPartner(
          InvitationAction(invitationId: invitation.invitationId),
          t,
        ),
      );
    }

    final h = (await api.localFamilies(author.token)).items.single;

    final relation = (await api.dailyQuestion(
      PhotoScope(family: h.familyId, member: h.member),
      author.token,
    )).relation;

    Future<CheckInBoard> peer(String action, {String? id}) => api.manualCheckIn(
      CheckInEdit(
        family: h.familyId,
        member: h.member,
        relation: relation,
        action: action,
        requestId: id ?? const Uuid().v4(),
        kind: 'departure',
        point: action == 'send' ? '0.5678,0.1234' : '',
      ),
      author.token,
    );
    await start();
    await hit('家人');
    await hit('家庭管理');
    await hit('主动报平安');
    link.drop = true;
    await hit('我到了');
    await hit('重试原操作');
    expect((await peer('read')).items.single.point, isEmpty);
    await hit('附一次位置');
    var expectedPoint = '0.1234,0.5678';
    const native = String.fromEnvironment('YY_NATIVE_POINT');
    if (native.isNotEmpty) {
      await hit('允许获取一次');
      final expected = find.textContaining(native == 'deny' ? '未获位置' : '位置预览');
      for (var i = 0; i < 300 && expected.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      if (native == 'deny') {
        expect(find.textContaining('未获位置'), findsOneWidget);
        await hit('我离开了');
        expect(
          (await peer('read')).items.every((i) => i.point.isEmpty),
          isTrue,
        );
        return;
      }
      if (native == 'coarse') {
        final preview = t.widget<Text>(expected).data!;
        expectedPoint = preview.split(' ').last;
        final pair = expectedPoint.split(',').map(double.parse).toList();
        expect(pair.first, closeTo(0.1234, 0.06));
        expect(pair.last, closeTo(0.5678, 0.06));
      }
    } else {
      await hit('模拟拒绝');
      await hit('我离开了');
      expect((await peer('read')).items.length, 2);
      await hit('附一次位置');
      await hit('模拟允许一次');
    }
    expect(find.textContaining(expectedPoint), findsOneWidget);
    link.drop = true;
    await hit('确认位置并报到达');
    expect(find.textContaining(expectedPoint), findsNothing);
    expect(find.text('重试原操作'), findsNothing);
    await hit('只核对送达情况');
    final items = (await peer('read')).items;
    expect(items.length, native.isEmpty ? 3 : 2);
    final shared = items.singleWhere((i) => i.visible);
    expect(shared.point, expectedPoint);
    await peer('cancel', id: shared.ticket);
    await hit('刷新消息');
    expect(find.textContaining(shared.point), findsNothing);
    await peer('send');
    await hit('刷新消息');
    await hit('停止共享');
    expect((await peer('read')).items.any((i) => i.visible), isFalse);
    await peer('send');
    await hit('刷新消息');
    final home = (await api.myFamilies(author.token)).items.single;
    await api.managePartnership(
      PartnershipAction(
        familyId: home.familyId,
        rosterVersion: home.rosterVersion,
        action: 'stop',
      ),
      author.token,
    );
    await hit('刷新消息');
    expect(find.textContaining('0.5678,0.1234'), findsNothing);
    await repo.signOut();
    await testAccount(repo, '139${suffix}3', '虚构晴');
    expect(find.textContaining('0.5678,0.1234'), findsNothing);
  });
}

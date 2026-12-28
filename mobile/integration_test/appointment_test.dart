import 'dart:convert';

import 'package:yangyang/features/reminders.dart' as reminders;
import 'package:yangyang/features/appointment_alert.dart';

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

  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) throw const ApiFailure('network');
    final result = await super.send(method, path, body: body, token: token);
    return result;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('家人页相约提醒、冷启和撤权', (t) async {
    const fixture = int.fromEnvironment('YY_FIXTURE');
    final vault = FlutterSecureStorage(
      aOptions: AndroidOptions(storageNamespace: 'appt316$fixture'),
      iOptions: IOSOptions(
        accountName: 'appt316$fixture',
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
    final suffix = '316$fixture';
    const cold = bool.fromEnvironment('READ_BACK');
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

    if (cold) {
      expect(
        await vault.containsKey(key: IdentityRepository.sessionKey),
        isTrue,
      );
      link.offline = true;
      await start();
      expect(find.text('已同意静音提醒'), findsNothing);

      link.offline = false;
      await hit('重新连接');
      await hit('家人');
      await hit('家庭管理');
      await hit('相约提醒');
      expect(find.text('已同意静音提醒'), findsOneWidget);
      final peer = await testSession(api, '139${suffix}2', '虚构小雨');
      final home = (await api.myFamilies(peer.token)).items.single;
      await api.managePartnership(
        PartnershipAction(
          familyId: home.familyId,
          rosterVersion: home.rosterVersion,
          action: 'stop',
        ),
        peer.token,
      );
      await hit('刷新约定');
      expect(find.text('已同意静音提醒'), findsNothing);
      expect(AppointmentAlert.current, isNull);
      await repo.signOut();
      await testAccount(repo, '139${suffix}3', '虚构晴');
      expect(
        await reminders.alerts.invokeMethod<String>('appointmentStatus'),
        'none',
      );
      return;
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
    Future<AppointmentBoard> act(String action, int rev, int due) =>
        api.coupleAppointment(
          AppointmentEdit(
            family: h.familyId,
            member: h.member,
            relation: relation,
            action: action,
            revision: rev,
            due: due,
            kind: 'wake',
          ),
          author.token,
        );
    int soon(int delay) =>
        DateTime.now().millisecondsSinceEpoch ~/ 1000 + delay;
    await reminders.vault.write(
      key: 'reminders.v1.$owner',
      value: jsonEncode({
        'rules': [
          [false, 0, 0],
          [true, 0, 0],
          [false, 0, 0],
        ],
        'seen': [],
      }),
    );
    await start();
    await hit('家人');
    await hit('家庭管理');
    await hit('相约提醒');
    await hit('检查系统通知权限');
    for (
      var i = 0;
      i < 150 &&
          await reminders.alerts.invokeMethod<bool>('authorized') != true;
      i++
    ) {
      await t.pump(const Duration(seconds: 1));
    }
    expect(await reminders.alerts.invokeMethod<bool>('authorized'), true);
    await hit('刷新约定');
    await hit('发给伴侣');
    expect(find.text('等待接受'), findsOneWidget);
    expect((await act('read', 0, 0)).ready, false);
    await hit('撤回提醒');
    await act('send', 2, soon(180));
    await hit('刷新约定');
    expect(AppointmentAlert.current, isNull);
    await hit('同意响铃');
    await hit('改为静音');
    await hit('关闭这条提醒');
    expect(AppointmentAlert.current, isNull);
    await act('withdraw', 6, 0);
    await act('send', 7, soon(14));
    await hit('刷新约定');
    const silent = bool.fromEnvironment('YY_APPOINTMENT_SILENT');
    await hit(silent ? '接受并静音' : '同意响铃');
    final statuses = <String>{};
    for (var i = 0; i < 68; i++) {
      await t.pump(const Duration(seconds: 1));
      final state = await reminders.alerts.invokeMethod<String>(
        'appointmentStatus',
      );
      if (statuses.add(state!)) debugPrint('appointment OS $state');
      if (state == 'pending') link.offline = true;
      if (state == 'delivered') break;
    }
    link.offline = false;
    expect(statuses, contains('pending'));
    expect(statuses, contains('delivered'));
    while (DateTime.now().millisecondsSinceEpoch ~/ 1000 <
        (await act('read', 0, 0)).due + 60) {
      await t.pump(const Duration(seconds: 2));
    }
    await hit('刷新约定');
    expect(find.text('上一条提醒已过期'), findsOneWidget);
    await act('send', 9, soon(1200));
    await hit('刷新约定');
    link.offline = true;
    await hit('接受并静音');
    link.offline = false;
    await hit('刷新约定');
    await hit('接受并静音');
    expect(find.text('已同意静音提醒'), findsOneWidget);
  });
}

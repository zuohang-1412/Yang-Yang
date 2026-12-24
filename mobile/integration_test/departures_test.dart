import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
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
  }) {
    if (offline && path.endsWith('/departures')) {
      throw const SocketException('offline');
    }
    return super.send(method, path, body: body, token: token);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('待办陪同预览、接受和取消', (t) async {
    await Future<void>.delayed(const Duration(seconds: 2));
    final n = Platform.isIOS ? 9188 : 9186;
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = _Link(), peer = Transport();
    addTearDown(link.close);
    addTearDown(peer.close);
    final repo = IdentityRepository(ApiClient(link), vault);
    await repo.login('1390000${n + 1}', 'fictional-test-${n + 1}');
    final api = ApiClient(peer);
    Future<void> settle() async {
      await t.pump(const Duration(seconds: 1));
      await t.pumpAndSettle();
    }

    Future<void> tap(String label) async {
      final f = find.text(label).first;
      for (var i = 0; i < 40 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(f, findsOneWidget, reason: label);
      await Scrollable.ensureVisible(t.element(f), alignment: .5);
      await t.pumpAndSettle();
      await t.tap(f);
      await settle();
    }

    await t.pumpWidget(
      ProviderScope(
        overrides: [identityProvider.overrideWithValue(repo)],
        child: const YangYangApp(),
      ),
    );
    await settle();
    await tap('待办');
    await tap('家庭日程与指派');
    await tap('共享日历');
    await tap('陪同任务');
    final session = await api.login(
      PasswordLogin(
        phone: '1390000$n',
        password: 'fictional-test-$n',
        device: Platform.operatingSystem,
      ),
    );
    final h = (await api.readCalendar(
      const CalendarSearch(query: ''),
      session.token,
    )).items.single;
    Future<List<DepartureCard>> tasks([
      String action = 'read',
      String token = '',
    ]) async => (await api.departureTasks(
      ScheduleRequest(owner: h.selfRef, action: action, token: token),
      session.token,
    )).cards;
    await tap('陪同人 · 家人$n · ${h.selfRef.substring(0, 8)}');
    final stamp = DateTime.now()
        .add(const Duration(days: 1))
        .toString()
        .substring(0, 16);
    await t.enterText(find.byKey(const ValueKey('departureTime')), stamp);
    await t.enterText(find.byKey(const ValueKey('departurePlace')), '北门');
    await tap('预览陪同邀请');
    expect(find.textContaining('仅发给'), findsOneWidget);
    expect((await tasks()).where((e) => e.state == 'pending'), isEmpty);
    await tap('确认发送陪同邀请');
    expect(find.text('发出 · 等待接受'), findsOneWidget);
    final c = (await tasks()).singleWhere((e) => e.state == 'pending');
    expect(c.place, '北门');
    await tasks('accept', c.token);
    await tap('刷新陪同任务');
    expect(find.text('发出 · 已约好'), findsOneWidget);
    link.offline = true;
    await tap('刷新陪同任务');
    expect(find.textContaining('北门'), findsNothing);
    link.offline = false;
    await tap('刷新陪同任务');
    await tap('取消本次陪同');
    expect(
      (await tasks()).singleWhere((e) => e.token == c.token).place,
      isEmpty,
    );
    expect(find.textContaining('北门'), findsNothing);
    final mine = (await repo.authenticated(
      (a, t) => a.readCalendar(const CalendarSearch(query: ''), t),
    )).items.single.selfRef;
    for (final accept in [false, true]) {
      final nonce = const Uuid().v4();
      final start = DateTime.now()
          .add(const Duration(days: 2))
          .millisecondsSinceEpoch;
      Future<DepartureCard> invite(String token) => api.departurePreview(
        DepartureDraft(
          nonce: nonce,
          owner: h.selfRef,
          recipient: mine,
          start: start,
          place: '西门',
          token: token,
        ),
        session.token,
      );
      final sent = await invite((await invite('')).token);
      await tap('刷新陪同任务');
      expect(find.text('收到 · 等待接受'), findsOneWidget);
      expect(find.textContaining('西门'), findsOneWidget);
      if (accept) {
        await tap('接受陪同');
        expect(find.text('收到 · 已约好'), findsOneWidget);
        expect(
          (await tasks()).singleWhere((e) => e.token == sent.token).state,
          'accepted',
        );
        await tap('取消本次陪同');
      } else {
        await tap('拒绝陪同');
      }
      expect(find.textContaining('西门'), findsNothing);
      expect(
        (await tasks()).singleWhere((e) => e.token == sent.token).place,
        isEmpty,
      );
    }
  });
}

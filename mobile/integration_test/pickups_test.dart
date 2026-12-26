import 'dart:async';

import 'package:yangyang/features/pickups.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Network extends Transport {
  Completer<void>? hold, options;
  int writes = 0;
  bool waiting = false;
  bool offline = false, lose = true;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) {
    if (path == '/v1/pickups' && method == 'POST') writes++;
    if (offline) throw const ApiFailure('network');
    return super.send(method, path, body: body, token: token).then((
      result,
    ) async {
      if (path == '/v1/care-options' && options != null) await options!.future;
      if (hold != null && path == '/v1/pickups' && method == 'POST') {
        waiting = true;
        await hold!.future;
      }
      if (lose && path == '/v1/pickups' && method == 'POST') {
        lose = false;
        throw const ApiFailure('network');
      }
      return result;
    });
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('单次接送与冷启', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = _Network();
    addTearDown(link.close);
    const n = int.fromEnvironment('PICKUP_PARENT');
    expect([8611, 8621], contains(n));
    expect(Uri.parse(Transport.origin).host, '127.0.0.1');
    final api = ApiClient(link);
    final repo = IdentityRepository(api, vault);
    Future<SignIn> login(int number) async {
      final d = await link.send('GET', '/fixture/$number');
      return api.login(
        PasswordLogin(
          phone: d['phone'],
          password: d['password'],
          device: d['device'],
        ),
      );
    }

    Future<void> see(String text) async {
      for (
        int i = 0;
        i < 120 && find.textContaining(text).evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.textContaining(text), findsWidgets, reason: text);
    }

    Future<void> hit(String text) async {
      await see(text);
      final f = find.textContaining(text).last;
      await Scrollable.ensureVisible(t.element(f), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    Future<void> open([SignIn? user]) async {
      await t.pumpWidget(const SizedBox());
      if (user != null) await repo.saveSession(user);
      final owner = (await repo.diaryOwner())!;
      await t.pumpWidget(
        MaterialApp(home: Scaffold(body: PickupLink(repo, owner))),
      );
      await hit('安排接送');
    }

    const location = '虚构云朵园';
    if (const bool.fromEnvironment('READ_BACK')) {
      expect(await repo.restore(), isNotNull);
      await open();
      await see(location);
      await repo.saveSession(await login(n + 2));
      await t.pump();
      expect(find.text(location), findsNothing);
      await open();
      await see('暂无接送安排');
      return;
    }
    final parent = await login(n);
    await open(parent);
    await hit('豆豆');
    await t.enterText(find.byType(TextField), location);
    await hit('家人${n + 2}');
    link.hold = Completer<void>();
    await hit('发出本次邀请');
    for (int i = 0; i < 25 && !link.waiting; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(link.waiting, isTrue);
    await t.enterText(find.byType(TextField), '虚构新草稿');
    link.hold!.complete();
    link.hold = null;
    await see('无法核对');

    await see('等待 家人${n + 2}');
    expect(find.text('虚构新草稿'), findsOneWidget);
    expect((await api.pickups(parent.token)).items.length, 1);
    final first = await login(n + 2);
    await open(first);
    await see('接受安排');
    expect(find.text(location), findsNothing);
    final before = link.writes;
    link.options = Completer<void>();
    await hit('接受安排');
    await see('无法核对');
    link.options!.complete();
    link.options = null;
    await see('接受安排');
    expect(link.writes, before);
    expect(find.text(location), findsNothing);
    await hit('接受安排');
    await see(location);
    await open(await login(n));
    await hit('邀请 家人${n + 3}');
    await see('等待 家人${n + 3}');
    final second = await login(n + 3);
    await open(second);
    await see('接受安排');
    expect(find.text(location), findsNothing);
    final row = (await api.pickups(second.token)).items.single;
    await open(await login(n + 2));
    await see(location);
    link.offline = true;
    await see('无法核对');
    expect(find.text(location), findsNothing);
    link.offline = false;
    await see(location);
    await api.changePickup(
      PickupRequest(
        requestId: row.requestId,
        revision: row.revision,
        action: 'accept',
      ),
      second.token,
    );
    await see('暂无接送安排');
    expect(find.text(location), findsNothing);
    await open(await login(n + 3));
    await see(location);
  });
}

import 'dart:convert';

import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:uuid/uuid.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'accounts.dart';

class SwitchLink extends Transport {
  bool offline = false;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) {
    if (offline) throw const ApiFailure('network');
    return super.send(method, path, body: body, token: token);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // Let iOS finish publishing its initial accessibility state before the test.
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('同步待办状态', (t) async {
    final link = SwitchLink();
    addTearDown(link.close);
    final c = ProviderContainer(
      overrides: [
        identityProvider.overrideWithValue(
          IdentityRepository(
            ApiClient(link),
            const FlutterSecureStorage(
              iOptions: IOSOptions(
                accessibility: KeychainAccessibility.unlocked_this_device,
              ),
            ),
          ),
        ),
      ],
    );
    addTearDown(c.dispose);
    c.listen(identityProvider, (_, _) {});
    final repo = c.read(identityProvider);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    const marker = 'test.status814final';
    final saved = await vault.read(key: marker);
    final peer = SwitchLink();
    addTearDown(peer.close);
    final api = ApiClient(peer);
    late String token;
    if (saved == null) {
      final suffix = DateTime.now().microsecondsSinceEpoch.toString().substring(
        9,
      );
      final phone = '139${suffix}1';
      final owner = (await testAccount(repo, phone, '虚构禾')).profile.yangyangId;
      final author = await testSession(api, '139${suffix}2', '虚构小雨');
      token = author.token;
      final invitation = await api.invitePartner(
        PartnerRequest(
          yangyangId: owner,
          requestId: const Uuid().v4(),
          intent: 'new_family',
        ),
        token,
      );
      await repo.authenticated(
        (a, t) => a.acceptPartner(
          InvitationAction(invitationId: invitation.invitationId),
          t,
        ),
      );
      final row = (await api.sendTodo(
        SendTodo(
          todo: const Uuid().v4(),
          recipient: (await api.todoBoard(token)).people.single.ref,
          title: '取件',
        ),
        token,
      )).items.single;
      await repo.authenticated(
        (a, t) => a.acceptTodo(AcceptTodo(requestId: row.requestId), t),
      );
      await vault.write(key: marker, value: token);
    } else {
      token = saved;
      link.offline = peer.offline = true;
    }
    final owner = (await repo.diaryOwner())!;
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await t.pumpAndSettle();
    Future<void> tap(String s) async {
      final f = find.text(s);
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await tap('私人日记');
    for (int i = 0; i < 60 && find.byType(TextField).evaluate().isEmpty; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }

    final list = t.widget<ListView>(find.byType(ListView).last).controller!;
    list.jumpTo(list.position.maxScrollExtent);
    await t.pumpAndSettle();
    await tap('待办');
    expect(list.offset, 0);
    Future<void> waitFor(bool Function() ready) async {
      for (int i = 0; i < 100 && !ready(); i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(ready(), isTrue);
    }

    await waitFor(
      () => t.widget<TextField>(find.byType(TextField).first).enabled == true,
    );

    if (saved == null) {
      await tap('开启本次指派同步');
      await waitFor(() => find.byType(CheckboxListTile).evaluate().isNotEmpty);
      final r = (await api.todoBoard(token)).items.single;
      await vault.write(key: '$marker.before', value: jsonEncode(r.toJson()));
      peer.offline = link.offline = true;
      final op = CompleteTodo(
        requestId: r.requestId,
        revision: r.revision,
        operatedMs: DateTime.now().millisecondsSinceEpoch,
      );
      await vault.write(key: '$marker.op', value: jsonEncode(op.toJson()));
      await expectLater(
        api.completeTodo(op, token),
        throwsA(isA<ApiFailure>()),
      );
      final box = find.byType(CheckboxListTile).first;
      await t.ensureVisible(box);
      await t.pumpAndSettle();
      await t.tap(box);
      await waitFor(
        () => find.textContaining('待核对 · 完成').evaluate().isNotEmpty,
      );
      debugPrint('OFFLINE814 OK');
      return;
    }
    expect(find.textContaining('待核对 · 完成'), findsOneWidget);
    final mine = jsonDecode(
      (await statusQueue(owner)).values.single,
    )['operatedMs'];
    final op = CompleteTodo.fromJson(
      jsonDecode((await vault.read(key: '$marker.op'))!),
    );
    debugPrint('COLD814 OK');
    peer.offline = link.offline = false;
    await api.completeTodo(op, token);
    await tap('开启本次指派同步');
    await waitFor(() => find.text('撤销完成 · 取件').evaluate().isNotEmpty);
    final done = (await api.completeTodo(op, token)).items.single;
    expect(done.senderMs, op.operatedMs);
    expect(done.recipientMs, mine);
    final before = AssignedTodo.fromJson(
      jsonDecode((await vault.read(key: '$marker.before'))!),
    );
    void same(AssignedTodo row) {
      expect(row.requestId, before.requestId);
      expect(row.todo, before.todo);
      expect(row.name, before.name);
      expect(row.accepted, true);
      expect(row.incoming, false);
      expect(find.textContaining('负责人 · 我'), findsOneWidget);
    }

    same(done);
    final incoming = (await repo.authenticated((a, t) => a.todoBoard(t)))
        .items
        .single;
    expect(incoming.incoming, true);
    expect(incoming.name, startsWith('虚构小雨 · '));
    String stamp(int ms) =>
        DateTime.fromMillisecondsSinceEpoch(ms)
            .toIso8601String()
            .substring(0, 19)
            .replaceFirst('T', ' ');
    expect(find.textContaining('完成人 · 我 · ${stamp(mine)}'), findsOneWidget);
    expect(
      find.textContaining('完成人 · ${incoming.name} · ${stamp(op.operatedMs)}'),
      findsOneWidget,
    );
    await tap('撤销完成 · 取件');
    await waitFor(() => find.byType(CheckboxListTile).evaluate().isNotEmpty);
    final undone = (await api.todoBoard(token)).items.single;
    same(undone);
    expect(undone.history.single.senderMs, op.operatedMs);
    expect(undone.history.single.recipientMs, mine);
    await vault.delete(key: '$marker.before');
    expect(undone.senderMs + undone.recipientMs, 0);
    await vault.delete(key: marker);
    await vault.delete(key: '$marker.op');
    debugPrint('SYNC814 OK');
  });
}

import 'dart:async';

import 'package:yangyang/features/visibility.dart';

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
  final sent = <int>[];
  final paths = <String>[];
  bool interrupt = true;
  final arrived = Completer<void>(), release = Completer<void>();
  int deliveries = 0;
  Completer<void>? hold;
  int checks = 0;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    paths.add(path);
    if (path.endsWith('/life/sample')) {
      final n = body!['upload']['sample'] as int;
      if (n == 3 && interrupt) offline = true;
      if (!offline) sent.add(n);
    }
    if (offline) throw const ApiFailure('network');
    final result = await super.send(method, path, body: body, token: token);
    if (path.endsWith('/life/verify') && hold != null) {
      checks++;
      await hold!.future;
    }
    if (path.endsWith('/life/foreground') && ++deliveries == 1) {
      arrived.complete();
      await release.future;
    }
    return result;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // Let iOS finish publishing its initial accessibility state before the test.
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('前台自动更新', (t) async {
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
    const marker = 'test.fg815b';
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
      Future<void> enable(ApiClient a, String t) async {
        final s = (await a.lifeBoard(t)).scopes.single;
        await a.changeLifeScope(
          LifeScope.fromJson({...s.toJson(), 'enabled': true}),
          t,
        );
      }

      await enable(api, token);
      await repo.authenticated(enable);
      final person = (await repo.authenticated(
        (a, t) => recipients(a, t, owner, null),
      )).keys.single;
      await diaryRows(
        owner,
        append: {
          'author': owner,
          'subject': '自己',
          'body': '虚构纸船',
          'time': DateTime.now().toIso8601String(),
          'date': false,
          'backup': false,
          'recipients': [person.json],
        },
      );
    } else {
      token = saved;
      link.offline = true;
      link.interrupt = false;
    }
    Future<void> wait(bool Function() ok, String label) async {
      for (int i = 0; i < 180 && !ok(); i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(ok(), true, reason: label);
    }

    Future<void> hit(Finder f) async {
      await wait(() => f.evaluate().isNotEmpty, f.toString());
      await Scrollable.ensureVisible(t.element(f), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await t.pumpAndSettle();
    await hit(find.text('私人日记'));
    if (saved == 'closed') {
      await wait(() => find.text('开启前台自动更新').evaluate().isNotEmpty, '关闭后重启');
      await t.pump(const Duration(seconds: 6));
      expect(link.paths.where((p) => p.endsWith('/life/verify')), isEmpty);
      link.offline = false;
      await hit(find.text('开启前台自动更新'));
      await hit(find.text('确认开启'));
      link.hold = Completer<void>();
      await hit(find.textContaining('允许续传模拟云备份'));
      await wait(() => link.checks == 1, '切家前核权');
      await hit(find.text('切换家庭'));
      // A cancelled picker permits a fresh poll, but never the earlier response.
      final old = link.hold!;
      link.hold = Completer<void>();
      old.complete();
      await t.pump(const Duration(milliseconds: 500));
      expect(link.paths.where((p) => p.contains('/quota')), isEmpty);
      await hit(find.text('取消'));
      await t.pump(const Duration(milliseconds: 400));
      expect(link.paths.where((p) => p.contains('/quota')), isEmpty);
      await wait(() => link.checks == 2, '退出前核权');
      await repo.signOut();
      link.hold!.complete();
      await t.pump(const Duration(seconds: 1));
      expect(link.paths.where((p) => p.contains('/quota')), isEmpty);
      expect(link.sent, isEmpty);
      await vault.delete(key: marker);
      debugPrint('815 closed');
    } else if (saved == null) {
      await hit(find.text('开启前台自动更新'));
      await hit(find.text('确认开启'));
      await hit(find.textContaining('允许续传模拟云备份'));
      await wait(() => link.offline, '中断第二项');
      expect(link.sent, [2]);
      await hit(find.widgetWithText(TextButton, '时光'));
      await hit(find.text('预览生活内容同步'));
      await hit(find.text('确认同步'));
      await t.drag(find.byType(ListView).last, const Offset(0, 1000));
      await t.pumpAndSettle();
      expect(
        (await diaryRows((await repo.diaryOwner())!)).single['approval'],
        isNotNull,
      );
      await wait(
        () => find.textContaining('未完成 2').evaluate().isNotEmpty,
        '离线待发',
      );
      expect((await api.lifeBoard(token)).items, isEmpty);
      await vault.write(key: marker, value: token);
      debugPrint('815 pending');
    } else {
      await wait(
        () => find.textContaining('未完成 2').evaluate().isNotEmpty,
        '离线重启',
      );
      expect(link.sent, isEmpty);
      Navigator.of(t.element(find.textContaining('未完成 2'))).pop();
      await t.pumpAndSettle();
      await wait(() => find.text('私人日记').evaluate().isNotEmpty, '返回首页');
      link.offline = false;
      await wait(() => link.arrived.isCompleted, '首页收到首个回执');
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      link.release.complete();
      await Future<void>.delayed(const Duration(seconds: 6));
      expect(link.sent, isEmpty);
      expect(link.deliveries, 1);
      expect(
        (await diaryRows((await repo.diaryOwner())!)).single['textPending'],
        true,
      );
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await wait(() => link.sent.isNotEmpty, '首页重新联网');
      await t.pump(const Duration(seconds: 1));
      await hit(find.text('私人日记'));
      await wait(
        () => find.textContaining('未完成 0').evaluate().isNotEmpty,
        '前台重连',
      );
      expect(link.sent, [3]);
      expect(link.deliveries, 2);
      expect((await api.lifeBoard(token)).items.single.content, '虚构纸船');
      expect(
        (await repo.authenticated((a, t) => a.quotaUsage(t))).usedBytes,
        1000,
      );
      link.hold = Completer<void>();
      await hit(find.textContaining('允许续传模拟云备份'));
      await wait(() => link.checks == 1, '关闭前核权');
      final before = link.paths.length;
      await hit(find.textContaining('关闭前台自动更新'));
      link.hold!.complete();
      await t.pump(const Duration(milliseconds: 400));
      expect(
        link.paths.skip(before).where((p) => p.contains('/quota')),
        isEmpty,
      );
      await wait(() => find.text('开启前台自动更新').evaluate().isNotEmpty, '关闭');

      await t.pump(const Duration(milliseconds: 300));
      expect(
        await vault.read(
          key:
              '${IdentityRepository.sessionKey}.foreground.${await repo.diaryOwner()}',
        ),
        isNull,
      );
      await vault.write(key: marker, value: 'closed');
      debugPrint('815 resumed');
    }
    expect(link.paths.where((p) => p.contains('/ai/')), isEmpty);
  });
}

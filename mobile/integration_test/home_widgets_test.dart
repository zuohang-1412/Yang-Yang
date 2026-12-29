// Before running, install this version and add a system widget on the launcher.
// Keep it installed with --no-uninstall. Supply an isolated YY_FIXTURE number
// and loopback YY_API_ORIGIN. Only the tap, lock and denied response are fakes.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/anniversary.dart';
import 'package:yangyang/features/diary.dart' show ForegroundHost;
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/features/todo.dart' show Todos;

import 'accounts.dart';

class _Link extends Transport {
  bool denied = false, offline = false;
  int? archiveReads;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (denied) throw const ApiFailure('forbidden');
    if (offline) throw const ApiFailure('network');
    final data = await super.send(method, path, body: body, token: token);
    if (archiveReads != null && path == '/v1/personal-archive') {
      archiveReads = archiveReads! + 1;
      if (archiveReads! >= 2) {
        data['ended'] = [
          {'family': 'fixture', 'relation': 'removed'},
        ];
      }
    }
    return data;
  }
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  if (Platform.isIOS) {
    setUpAll(() async {
      final previous = binding.framePolicy;
      binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
      runApp(const SizedBox.shrink());
      await binding.waitUntilFirstFrameRasterized;
      await binding.endOfFrame;
      binding.framePolicy = previous;
    });
  }
  testWidgets('桌面组件锁定、核权、双路由和会话清空', (t) async {
    const number = int.fromEnvironment('YY_FIXTURE');
    expect(number, inInclusiveRange(1000, 9999));
    expect(Transport.origin, startsWith('http://127.0.0.1:'));
    const native = MethodChannel('yangyang/home');
    expect(
      await native.invokeMethod<bool>('active'),
      isTrue,
      reason: '先在系统桌面添加秧秧组件并保留安装',
    );
    final name = 'home$number';
    final link = _Link();
    final repo = IdentityRepository(
      ApiClient(link),
      FlutterSecureStorage(
        aOptions: AndroidOptions(storageNamespace: name),
        iOptions: IOSOptions(
          accountName: name,
          accessibility: KeychainAccessibility.unlocked_this_device,
        ),
      ),
    );
    addTearDown(link.close);
    if (!const bool.fromEnvironment('READ_BACK')) {
      await testAccount(repo, '139000${number}1', '虚构桌面');
    }
    expect(await repo.diaryOwner(), isNotNull);
    const proxy = MethodChannel('test/home');
    String? tap = 'today';
    final writes = <Map>[];
    binding.defaultBinaryMessenger.setMockMethodCallHandler(proxy, (
      call,
    ) async {
      if (call.method == 'take') {
        final kind = tap;
        tap = null;
        return kind;
      }
      final result = await native.invokeMethod<Object?>(
        call.method,
        call.arguments,
      );
      if (call.method == 'publish') writes.add(call.arguments as Map);
      return result;
    });
    addTearDown(
      () =>
          binding.defaultBinaryMessenger.setMockMethodCallHandler(proxy, null),
    );
    final nav = GlobalKey<NavigatorState>();
    bool unlocked = false;
    await t.pumpWidget(
      ProviderScope(
        overrides: [identityProvider.overrideWithValue(repo)],
        child: MaterialApp(
          navigatorKey: nav,
          builder: (_, child) => ForegroundHost(
            navigator: nav,
            unlocked: () => unlocked,
            homeChannel: proxy,
            child: child!,
          ),
          home: const Scaffold(),
        ),
      ),
    );
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 100 && !done(); i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(done(), isTrue);
    }

    await t.pump(const Duration(seconds: 3));
    expect(tap, 'today');
    expect(find.byType(Todos), findsNothing);
    unlocked = true;
    link.denied = true;
    await until(() => writes.isNotEmpty);
    expect(writes.last, isEmpty);
    expect(find.byType(Todos), findsNothing);
    link.denied = false;
    tap = 'today';
    await until(() => find.byType(Todos).evaluate().isNotEmpty);
    expect(writes.last.keys, contains('today'));
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await t.pump();
    expect(find.byType(Todos), findsNothing);
    expect(find.byType(Todos, skipOffstage: false), findsOneWidget);
    link.denied = true;
    tap = 'today';
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pump();
    expect(find.byType(Todos), findsNothing);
    await until(() => writes.last.isEmpty);
    await t.pumpAndSettle();
    expect(find.byType(Todos), findsNothing);
    link.denied = false;
    tap = 'days';
    await until(() => find.byType(Anniversaries).evaluate().isNotEmpty);
    expect(find.byType(Todos), findsNothing);
    link.archiveReads = 0;
    tap = 'days';
    await until(() => writes.last.isEmpty);
    await t.pumpAndSettle();
    expect(find.byType(Anniversaries), findsNothing);
    link.archiveReads = null;
    link.offline = true;
    tap = 'today';
    await until(() => writes.last['expires'] == 1);
    expect(writes.last, {'expires': 1});
    expect(find.byType(Todos), findsNothing);
    link.offline = false;
    tap = 'days';
    await until(() => find.byType(Anniversaries).evaluate().isNotEmpty);
    await repo.signOut();
    await until(() => writes.last.isEmpty);
    await t.pumpAndSettle();
    expect(find.byType(Anniversaries), findsNothing);
    expect(await repo.diaryOwner(), isNull);
    expect(writes.last, isEmpty);
    await testAccount(repo, '139000${number}2', '虚构换号');
    tap = 'today';
    await until(() => find.byType(Todos).evaluate().isNotEmpty);
    expect(writes.last['today'], 0);
    expect(writes.last.containsKey('days'), isFalse);
    await repo.signOut();
    await until(() => writes.last.isEmpty);
    await t.pumpAndSettle();
    expect(find.byType(Todos), findsNothing);
    if (const bool.fromEnvironment('EXPIRED')) {
      await native.invokeMethod<void>('publish', {
        'today': 7,
        'days': 8,
        'expires': DateTime.now()
            .subtract(const Duration(minutes: 1))
            .millisecondsSinceEpoch,
      });
    }
  });
}

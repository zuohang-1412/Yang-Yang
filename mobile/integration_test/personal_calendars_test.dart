import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/account_storage.dart'
    show serverRecordsEnabled;
import 'package:yangyang/features/calendar.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Delayed extends Transport {
  final release = Completer<void>();
  bool waiting = false;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    final result = await super.send(method, path, body: body, token: token);
    if (path == '/v1/calendar/read' &&
        body?['query'] == '父家' &&
        !release.isCompleted) {
      waiting = true;
      await release.future;
    }
    return result;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('F05 豆豆查看本人和两家日程', (t) async {
    await Future<void>.delayed(const Duration(seconds: 2));

    const cross = bool.fromEnvironment('YY_CROSS');
    const n = cross ? int.fromEnvironment('YY_FIXTURE') : 9830;
    const vault = FlutterSecureStorage(
      aOptions: AndroidOptions(storageNamespace: 'calendar$n'),
      iOptions: IOSOptions(
        accountName: "calendar$n",
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = _Delayed();
    if (cross) await link.send("POST", "/cal/$n/setup");
    addTearDown(link.close);
    final repo = IdentityRepository(ApiClient(link), vault);
    await repo.login('1390000$n', 'fictional-test-$n');
    final homes = (await repo.authenticated(
      (a, t) => a.readCalendar(const CalendarSearch(query: ''), t),
    )).items;
    Future<void> settle() async {
      await t.pump(const Duration(seconds: 1));
      await t.pumpAndSettle();
    }

    Future<void> tap(String label) async {
      debugPrint('日历 $label');
      for (var i = 0; i < 120 && find.text(label).evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 50));
      }
      final f = find.text(label).last;
      await Scrollable.ensureVisible(t.element(f), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(f);
      await settle();
    }

    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    if (cross && serverRecordsEnabled) {
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: SharedCalendar(
                repo: repo,
                verify: () async => true,
                initiallyOpen: true,
              ),
            ),
          ),
        ),
      );
      await settle();
    } else {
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
    }
    await tap('个人视图');
    for (final title in ['本人跑步', '父家散步', '母家读书']) {
      expect(find.text(title), findsOneWidget);
    }
    expect(find.textContaining('未授权聚餐'), findsNothing);
    if (cross) {
      String label(String title) {
        final h = homes.singleWhere(
          (h) => h.events.any((e) => e.title == title),
        );
        return '${h.name} · ${h.selfRef.substring(0, 5)}';
      }

      final first = label('父家散步'), second = label('母家读书');
      await tap(first);
      expect(find.textContaining('父家散步'), findsOneWidget);
      Future<void> search(String text) async {
        final field = find.byWidgetPredicate(
          (w) => w is TextField && w.decoration?.labelText == '在当前范围查标题',
        );
        await t.enterText(field, text);
        FocusManager.instance.primaryFocus?.unfocus();
        await t.pumpAndSettle();
        final submit = find.text('搜索').last;
        await Scrollable.ensureVisible(t.element(submit), alignment: 0.5);
        await t.pumpAndSettle();
        await t.tap(submit);
      }

      await search('父家');
      for (var i = 0; i < 100 && !link.waiting; i++) {
        await t.pump(const Duration(milliseconds: 50));
      }
      expect(link.waiting, isTrue);
      await tap(second);
      link.release.complete();
      await settle();
      expect(find.textContaining('母家读书'), findsOneWidget);
      expect(find.textContaining('父家'), findsNothing);
      expect(find.textContaining('未授权聚餐'), findsNothing);
      await search('父家');
      await settle();
      expect(find.textContaining('父家散步'), findsNothing);
      expect(find.textContaining('母家读书'), findsNothing);
      await tap('个人视图');
      await link.send('POST', '/cal/$n/revoke');
      await tap('联网刷新或重试');
      expect(find.textContaining('父家散步'), findsOneWidget);
      expect(find.textContaining('母家读书'), findsNothing);
      expect(find.textContaining('$second · 1 项'), findsNothing);
      await t.pumpWidget(const SizedBox.shrink());
      return;
    }
    for (final h in homes) {
      await tap('${h.name} · ${h.selfRef.substring(0, 5)}');
      expect(find.text('我的日程 · 1 项'), findsNothing);
      expect(find.text('在当前范围查标题'), findsOneWidget);
      await tap('个人视图');
      expect(find.text('本人跑步'), findsOneWidget);
    }
  });
}

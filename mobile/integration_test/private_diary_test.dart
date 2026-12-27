import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/account_storage.dart';
import 'package:yangyang/features/diary.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/main.dart' as app;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('两位仍在协助的家长和孩子轮用同一设备', (t) async {
    const fixture = int.fromEnvironment('YY_FIXTURE');
    expect(serverRecordsEnabled, isTrue);
    expect(fixture, inInclusiveRange(1000, 9997));
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    Future<void> settle() async {
      await t.pump(const Duration(milliseconds: 350));
      await t.pumpAndSettle();
    }

    Future<void> tap(Finder f) async {
      FocusManager.instance.primaryFocus?.unfocus();
      await settle();
      expect(
        f,
        findsOneWidget,
        reason: t
            .widgetList<Text>(find.byType(Text))
            .map((e) => e.data)
            .join(','),
      );
      await t.ensureVisible(f);
      await settle();
      await t.tap(f.hitTestable());
      await settle();
    }

    Future<void> login(int n) async {
      await t.enterText(find.byType(TextField).first, '1390000$n');
      await t.enterText(find.byType(TextField).at(1), 'fictional-test-$n');
      await tap(find.text('登录'));
      expect(find.byTooltip('个人空间'), findsOneWidget);
    }

    Future<void> logout() async {
      await tap(find.text('我的').last);
      await tap(find.text('退出此设备'));
      await tap(find.text('确认退出'));
      expect(find.text('手机号登录'), findsOneWidget);
    }

    const title = '蓝豆苗的秘密';
    const body = '我给它画了三颗星';
    Future<void> write(String name, String text) async {
      await tap(find.byTooltip('新建'));
      await tap(find.text('日记'));
      for (final entry in {'entryTitle': name, 'entryBody': text}.entries) {
        final f = find.byKey(ValueKey(entry.key));
        await t.ensureVisible(f);
        expect(t.widget<TextField>(f).enableSuggestions, isFalse);
        await t.enterText(f, entry.value);
      }
      await tap(find.text('保存'));
      expect(find.text(name), findsWidgets);
    }

    Future<void> search(String query) async {
      await tap(find.byTooltip('搜索时光'));
      final f = find.byType(TextField).last;
      expect(t.widget<TextField>(f).controller!.text, isEmpty);
      await t.enterText(f, query);
      await tap(find.text('搜索'));
    }

    // 测试进程可选的回环开关，只切断本测试服务的连接。
    Future<void> gate(bool online) async {
      final socket = await Socket.connect(InternetAddress.loopbackIPv4, 19266);
      try {
        socket.writeln(online ? 'on' : 'off');
        await socket.flush();
        expect(
          await utf8.decoder
              .bind(socket)
              .join()
              .timeout(const Duration(seconds: 5)),
          'ok\n',
        );
      } finally {
        socket.destroy();
      }
    }

    const offlineBoot =
        bool.fromEnvironment('READ_BACK') &&
        bool.fromEnvironment('YY_DIARY_GATE');
    if (offlineBoot) await gate(false);
    try {
      app.main();
      await settle();
      if (offlineBoot) {
        expect(find.text('重新连接'), findsOneWidget);
        expect(find.text(title), findsNothing);
        expect(find.byType(StoryPhoto), findsNothing);
      }
    } finally {
      if (offlineBoot) await gate(true);
    }
    if (offlineBoot) await tap(find.text('重新连接'));
    if (!const bool.fromEnvironment('READ_BACK')) {
      if (find.byTooltip('个人空间').evaluate().isNotEmpty) await logout();
      await login(fixture + 2);
      await write(title, body);
      await tap(find.byTooltip('新建'));
      await tap(find.byKey(const ValueKey('create-album')));
      final data = (await rootBundle.load('assets/bud.png')).buffer
          .asUint8List();
      final messenger = t.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        clipChannel,
        (call) async => call.method == 'pickJournalMedia' ? [data] : null,
      );
      try {
        await tap(find.byKey(const ValueKey('add-media')));
        expect(find.byTooltip('移除第1项'), findsOneWidget);
      } finally {
        messenger.setMockMethodCallHandler(clipChannel, null);
      }
      await t.enterText(find.byKey(const ValueKey('entryBody')), '秘密图片');
      await tap(find.text('保存'));
    }
    final child = (await accountStorage.diaryOwner())!;
    final records = await diaryRows(child);
    expect(records, hasLength(2));
    expect(records.where((e) => e['photo'] != null), hasLength(1));
    await tap(find.text('时光').last);
    expect(
      find.descendant(
        of: find.byType(StoryPhoto),
        matching: find.byType(RawImage),
      ),
      findsWidgets,
    );
    await search('蓝豆苗');
    await tap(find.text(title).first);
    expect(find.text(body), findsOneWidget);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await t.pump();
    expect(find.text(body), findsNothing);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle();
    if (find.text(body).evaluate().isNotEmpty) {
      await t.binding.handlePopRoute();
      await settle();
    }
    expect(find.text(title), findsWidgets);
    await tap(find.byTooltip('搜索时光'));
    await t.enterText(find.byType(TextField).last, '暂存的秘密');
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await t.pump();
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle();
    expect(find.text('搜索当前时光'), findsNothing);
    expect(find.text('暂存的秘密', skipOffstage: false), findsNothing);
    expect(find.text(title), findsWidgets);
    if (!const bool.fromEnvironment('READ_BACK')) return;
    final old = await accountStorage.authenticatedOwner(
      child,
      (_, token) async => token,
    );
    await logout();
    await expectLater(diaryRows(child), throwsStateError);
    final transport = Transport();
    addTearDown(transport.close);
    final api = ApiClient(transport);
    await expectLater(
      api.privateRecordIndex(old),
      throwsA(
        isA<ApiFailure>().having((e) => e.code, 'code', 'sign_in_required'),
      ),
    );
    for (final n in [fixture, fixture + 1]) {
      await login(n);
      final owner = (await accountStorage.diaryOwner())!;
      await accountStorage.authenticatedOwner(owner, (api, token) async {
        final devices = await api.deviceBoard(token);
        if (!devices.here.trusted) {
          expect(devices.canRecover, isTrue);
          final approved = await api.approveDevice(
            DeviceApproval(
              password: 'fictional-test-$n',
              recover: true,
              code: devices.here.code,
            ),
            token,
          );
          expect(approved.trusted, isTrue);
        }
      });
      final control = '散步记录$n';
      await write(control, '今天走过小桥');
      await tap(find.text('首页').last);
      await tap(find.text('我的助手'));
      expect(find.byKey(ValueKey(('assistant', owner))), findsOneWidget);
      expect(find.textContaining('蓝豆苗'), findsNothing);
      await t.binding.handlePopRoute();
      await settle();
      await tap(find.text('时光').last);
      expect(find.text(control), findsOneWidget);
      expect(find.textContaining('蓝豆苗'), findsNothing);
      expect(find.textContaining(body), findsNothing);
      expect(find.byType(StoryPhoto), findsNothing);
      expect((await diaryRows(owner)).single['title'], control);
      await expectLater(diaryRows(child), throwsStateError);
      await expectLater(timelineRows(child), throwsStateError);
      await expectLater(homeSummary(child, DateTime.now()), throwsStateError);
      await accountStorage.authenticatedOwner(owner, (api, token) async {
        final items = (await api.privateRecordIndex(token)).items
            .where((e) => e.kind == 'diary');
        expect(items, hasLength(1));
        final board = await api.lifeBoard(token);
        expect(board.items, isEmpty);
        final scope = board.scopes.single;
        final media = await api.mediaBoard(
          PhotoScope(family: scope.family, member: scope.member),
          token,
        );
        expect(media.items, isEmpty);
        for (final r in records) {
          await expectLater(
            api.readPrivateRecord(
              RecordKey(kind: 'diary', record: r['id']),
              token,
            ),
            throwsA(
              isA<ApiFailure>().having((e) => e.code, 'code', 'record_missing'),
            ),
          );
        }
      });
      if (const bool.fromEnvironment('YY_DIARY_GATE')) {
        await gate(false);
        try {
          await expectLater(
            accountStorage.authenticatedOwner(
              owner,
              (api, token) => api.privateRecordIndex(token),
            ),
            throwsA(isA<ApiFailure>().having((e) => e.code, 'code', 'network')),
          );
          await search('散步');
          expect(find.text(control), findsOneWidget);
          expect(find.byType(StoryPhoto), findsNothing);
          expect(find.textContaining('蓝豆苗'), findsNothing);
          await tap(find.byKey(const ValueKey('reset-filters')));
        } finally {
          await gate(true);
        }
      }
      await search('蓝豆苗');
      expect(find.text('没有找到匹配的记录'), findsOneWidget);
      await logout();
    }
    await login(fixture + 2);
    await tap(find.text('时光').last);
    expect(find.text(title), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(StoryPhoto),
        matching: find.byType(RawImage),
      ),
      findsWidgets,
    );
  });
}

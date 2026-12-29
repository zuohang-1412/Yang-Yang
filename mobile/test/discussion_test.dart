import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/calendar.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/features/reminders.dart'
    show fingerprint, deliverReminder;
import 'package:yangyang/features/repeat_page.dart';

VisibleAppointment event({
  String title = '野餐',
  String notice = '',
  String thread = '',
}) => VisibleAppointment(
  key: 'key',
  book: '家',
  title: title,
  place: '园',
  start: 10,
  end: 20,
  day: false,
  first: 0,
  second: 0,
  guests: const [CalendarRef(ref: 'peer')],
  owner: 'me',
  changed: 0,
  thread: thread,
  notice: notice,
);
CalendarHome home(VisibleAppointment e) => CalendarHome(
  grants: const [],
  selfRef: 'me',
  name: '家',
  people: const [],
  revision: 1,
  books: '家',
  events: [e],
  slots: const [],
  windows: const [],
);

class _Transport extends Transport {
  final operations = <String>[];
  Completer<void>? hold;
  bool denied = false;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (denied) throw const ApiFailure('event');
    if (body!['action'] == 'comment') {
      operations.add(body['operation'] as String);
      if (operations.length == 1) throw const ApiFailure('network');
    }
    await hold?.future;
    return const DiscussionView(
      lead: 'me',
      lines: [EventLine(author: 'peer', message: '虚构评论', attachment: '')],
    ).toJson();
  }
}

class _Repo extends Fake implements IdentityRepository {
  final link = _Transport();
  @override
  Future<T> authenticated<T>(Future<T> Function(ApiClient, String) request) =>
      request(ApiClient(link), 'fixture');
}

void main() {
  test('v0.19.8 原始顺序，加入讨论与更新评论均不改变来源，编辑约定失效', () {
    final old = fingerprint(
      '["me",{"key":"key","book":"家","title":"野餐","place":"园","start":10,"end":20,"day":false,"first":0,"second":0,"guests":[{"ref":"peer"}],"owner":"me","changed":0}]',
    );
    for (final e in [
      event(),
      event(thread: 'first'),
      event(thread: 'first', notice: 'posted'),
    ]) {
      expect(eventSource(home(e), e), old);
    }
    expect(eventSource(home(event()), event(title: '变更')), isNot(old));
  });
  test('讨论提醒只含标识，投递前撤权不展示', () async {
    final e = event(thread: 'thread', notice: 'op');
    final fresh = calendarSignals(Calendars(items: [home(e)]), 0, 0).toSet();
    expect(fresh, {'discussion:me:thread:op'});
    var shown = false;
    final seen = <String>{};
    await deliverReminder(
      seen: seen,
      fresh: fresh,
      save: () async => true,
      verify: () async =>
          calendarSignals(const Calendars(items: []), 0, 0).any(fresh.contains),
      allowed: () => true,
      show: () async => shown = true,
    );
    expect(shown, isFalse);
    expect(seen, isEmpty);
  });
  Future<void> open(WidgetTester t, _Repo repo) async {
    await t.pumpWidget(
      MaterialApp(
        home: EventDiscussion(
          home: home(event()),
          event: event(),
          repo: repo,
          verify: () async => true,
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  for (final change in ['换号', '切家', '系统撤权']) {
    testWidgets('$change清除原生快捷入口，回来不能复用', (t) async {
      const channel = MethodChannel('yangyang/reminders');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      String? id;
      var allowed = true;
      final removed = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        final args = call.arguments as Map;
        if (call.method == 'postEntry') id = args['id'];
        if (call.method == 'removeEntry') removed.add(args['id']);
        if (call.method == 'authorized') return allowed;
        return call.method != 'consumeEntry';
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await open(t, _Repo());
      await t.tap(find.text('锁屏与手表快捷入口'));
      await t.pumpAndSettle();
      await t.tap(find.text('倒数日'));
      await t.pumpAndSettle();
      expect(id, isNotNull);
      if (change == '换号') {
        IdentityRepository.sessionRevision.value++;
      } else if (change == '切家') {
        IdentityRepository.receiptScope.value++;
      } else {
        allowed = false;
        await t.pump(const Duration(seconds: 5));
      }
      await t.pumpAndSettle();
      expect(removed, [id]);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpAndSettle();
      expect(find.textContaining('已请求系统显示'), findsNothing);
      if (allowed) expect(find.text('虚构评论'), findsNothing);
      await t.pumpWidget(const SizedBox());
    });
  }
  testWidgets('断网清屏，恢复核权后相同操作号重试', (t) async {
    final repo = _Repo();
    await open(t, repo);
    await t.enterText(find.byType(TextField), '虚构');
    await t.tap(find.text('发送评论'));
    await t.pumpAndSettle();
    expect(find.text('虚构评论'), findsNothing);
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    await t.tap(find.text('重试上次操作'));
    await t.pumpAndSettle();
    expect(repo.link.operations.length, 2);
    expect(repo.link.operations.toSet().length, 1);
    await t.pumpWidget(const SizedBox());
  });
  for (final change in [true, false]) {
    testWidgets(change ? '换号阻断迟到响应' : '迟到响应二次核权失败清屏', (t) async {
      final repo = _Repo();
      repo.link.hold = Completer();
      await open(t, repo);
      if (change) {
        IdentityRepository.sessionRevision.value++;
      } else {
        repo.link.denied = true;
      }
      repo.link.hold!.complete();
      await t.pumpAndSettle();
      expect(find.text('虚构评论'), findsNothing);
      await t.pumpWidget(const SizedBox());
    });
  }
}

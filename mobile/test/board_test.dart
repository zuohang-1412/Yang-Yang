import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/calendar.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'package:yangyang/features/repeat_page.dart';

import 'discussion_test.dart' show event, home;

class _Link extends Transport {
  final hold = Completer<void>();
  final requests = <CalendarEdit>[];
  final writes = <String>[];
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (path.endsWith('/save')) {
      requests.add(CalendarEdit.fromJson(body!));
      writes.add(body.toString());
      if (writes.length == 1) throw const ApiFailure('network');
      await hold.future;
      return {};
    }
    return Calendars(items: [home(event())]).toJson();
  }
}

class _Repo extends Fake implements IdentityRepository {
  final link = _Link();
  @override
  Future<T> authenticated<T>(Future<T> Function(ApiClient, String) request) =>
      request(ApiClient(link), 'fixture');
}

void main() {
  test('旧数据缺字段时读取默认值，看板变更保持重复安排来源', () {
    final old = event().toJson()
      ..remove('stage')
      ..remove('priority')
      ..remove('steps')
      ..remove('tag');
    final initial = VisibleAppointment.fromJson(old);
    final moved = VisibleAppointment.fromJson({
      ...old,
      'stage': 2,
      'tag': '旅行',
      'priority': 1,
      'steps': [
        {'label': '行李', 'done': true},
      ],
    });
    expect(initial.steps, isEmpty);
    expect(
      eventSource(home(initial), initial),
      eventSource(home(moved), moved),
    );
  });
  testWidgets('清单编辑保留原事项和接收人，标题筛选可恢复', (t) async {
    final repo = _Repo();
    await t.pumpWidget(
      MaterialApp(
        home: ListBoard(repo: repo, member: 'me', verify: () async => true),
      ),
    );
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), '无匹配');
    await t.pump();
    expect(find.text('野餐'), findsNothing);
    await t.enterText(find.byType(TextField), '野');
    await t.pump();
    await t.tap(find.text('野餐'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).at(1), '出行');
    await t.enterText(find.byType(TextField).at(2), '带水');
    await t.ensureVisible(find.text('保存清单'));
    await t.pumpAndSettle();
    await t.tap(find.text('保存清单'));
    await t.pumpAndSettle();
    final card = repo.link.requests.single.events.single;
    expect(card.key, 'key');
    expect(card.guests.single.ref, 'peer');
    expect(card.steps.single.label, '带水');
    expect(card.tag, '出行');
  });

  testWidgets('断网重试使用原版本，换号后迟到响应不得重显', (t) async {
    final repo = _Repo();
    await t.pumpWidget(
      MaterialApp(
        home: ListBoard(repo: repo, member: 'me', verify: () async => true),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.text('套用模板'));
    await t.pumpAndSettle();
    await t.tap(find.text('重试保存'));
    await t.pump();
    expect(repo.link.writes.length, 2);
    expect(repo.link.writes.first, repo.link.writes.last);
    IdentityRepository.sessionRevision.value++;
    repo.link.hold.complete();
    await t.pumpAndSettle();
    expect(find.textContaining('野餐'), findsNothing);
  });
}

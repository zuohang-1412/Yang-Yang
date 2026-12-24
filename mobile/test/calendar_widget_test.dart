import 'dart:async';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/features/calendar.dart';

class CalendarTransport extends Transport {
  Completer<void>? delay;
  List<VisibleAppointment>? today;
  int writes = 0;
  bool granted = true;
  int revision = 0;
  CalendarEdit? saved;
  String guestName = '远';
  bool offline = false, mealMode = false;
  Completer<void>? mealDelay;
  bool families = false, removed = false, revoked = false;
  final searches = <String>[];
  String query = '';
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (path.endsWith('/departures')) {
      await delay?.future;
      if (revoked) throw const ApiFailure('revoked');
      return DepartureList(
        cards: [
          DepartureCard(
            token: 'opaque',
            incoming: true,
            peer: '远',
            start: 1900000000000,
            place: '${body!["owner"]}门口',
            state: 'pending',
          ),
        ],
      ).toJson();
    }
    if (path.endsWith('/meal-invite')) {
      expect(body!['ref'], 'first-guest');
      if (body['token'] != '') writes++;
      await mealDelay?.future;
      return const ScheduleCard(
        token: 'original',
        sender: '甲',
        recipient: '奶奶 · YY001',
        incoming: false,
        title: '一起聚餐',
        place: '',
        start: 1,
        end: 7200001,
        day: false,
        state: 'preview',
      ).toJson();
    }
    if (path.endsWith('/meal')) {
      expect((body!['guests'] as List).map((g) => g['ref']), [
        'first-guest',
        'other-guest',
      ]);
      await mealDelay?.future;
      if (offline) throw const ApiFailure('network');
      final ranges = [
        if (!revoked)
          for (final id in ['first', 'other'])
            Slot(ref: '$id-guest', start: 1, end: 4200000000000),
      ];
      return MealTimes(allowed: ranges, available: ranges).toJson();
    }
    if (path.endsWith('/read')) searches.add(body!['query'] as String);
    if (path.endsWith('/personal')) {
      writes++;
      await delay?.future;
      return const CommonResult(
        source: '',
        saved: true,
        confirmed: true,
        slots: [],
      ).toJson();
    }
    if (path.endsWith('/common') && body!['action'] != 'check') writes++;
    await delay?.future;
    if (offline) throw const ApiFailure('network');
    if (path.endsWith('/invitations')) {
      if (body!['action'] != 'read') writes++;
      return ScheduleBox(
        family: '小家',
        cards: [
          if (granted)
            const ScheduleCard(
              token: 'one',
              sender: '同名 · YY1',
              recipient: '同名 · YY2',
              incoming: true,
              title: '陪同',
              place: '虚构门诊',
              start: 1900000000000,
              end: 1900001800000,
              day: false,
              state: 'pending',
            ),
        ],
      ).toJson();
    }
    if (path.endsWith('/common')) {
      return CommonResult(
        source: "test",
        saved: false,
        confirmed: granted,
        slots: [
          Slot(
            ref: 'first',
            start: body!['monday'],
            end: body['monday'] + 3600000,
          ),
        ],
      ).toJson();
    }
    if (path.endsWith('/save')) {
      saved = CalendarEdit.fromJson(body!);
      revision++;
      return {};
    }
    query = body!['query'];
    return Calendars(
      items: [
        for (final ref in [if (!removed) 'first', 'other'])
          CalendarHome(
            grants: const [],
            selfRef: ref,
            name: '家',
            people: [
              CalendarMember(ref: ref, name: '禾'),
              CalendarMember(
                ref: mealMode ? '$ref-guest' : 'guest',
                name: guestName,
              ),
            ],
            revision: revision,
            books: '家事\n工作',
            events:
                today ??
                [
                  if (families
                      ? (!(revoked && ref == 'first') &&
                            (ref == 'first' ? '父家散步' : '母家读书').contains(query))
                      : query.isEmpty)
                    VisibleAppointment(
                      key: 'hidden',
                      book: '工作',
                      title: families
                          ? (ref == 'first' ? '父家散步' : '母家读书')
                          : '会议',
                      place: '',
                      start: families
                          ? DateTime.now().millisecondsSinceEpoch
                          : 1800000000000,
                      end: families
                          ? DateTime.now().millisecondsSinceEpoch + 1000
                          : 1800003600000,
                      day: false,
                      first: 0,
                      second: 0,
                      guests: [],
                      owner: families ? 'guest' : ref,
                      changed: 0,
                    ),
                ],
            slots: [
              if (today != null)
                Slot(
                  ref: "guest",
                  start: DateTime.now().millisecondsSinceEpoch,
                  end: DateTime.now().millisecondsSinceEpoch + 3600000,
                ),
            ],
            windows: [
              if (!mealMode)
                const Slot(
                  ref: 'guest',
                  start: 1800000000000,
                  end: 1800003600000,
                ),
            ],
          ),
      ],
    ).toJson();
  }
}

void main() {
  test('本地今天截断跨午夜，相邻不重叠', () {
    final day = DateTime(2026, 12, 22);
    final m = day.millisecondsSinceEpoch;
    VisibleAppointment event(int a, int b) => VisibleAppointment(
      key: 'same',
      book: '',
      title: '同名',
      place: '',
      start: m + a,
      end: m + b,
      day: false,
      first: 0,
      second: 0,
      guests: [],
      owner: 'first',
      changed: 0,
    );
    expect(todayOverlap(event(-20, 10), event(-10, 20), day), (m, m + 10));
    expect(todayOverlap(event(-20, 10), event(10, 20), day), isNull);
  });
  testWidgets('删除或断网立即收起，未选事项不进入依据', (t) async {
    FlutterSecureStorage.setMockInitialValues({
      IdentityRepository.sessionKey: 'test',
    });
    final transport = CalendarTransport();
    addTearDown(transport.close);
    final repo = IdentityRepository(
      ApiClient(transport),
      const FlutterSecureStorage(),
    );
    final m = DateTime.now().millisecondsSinceEpoch;
    final rows = [
      for (final name in ['一', '二', '三'])
        VisibleAppointment(
          key: name == '三' ? 'third' : 'same',
          book: '家事',
          title: name == '三' ? name : '同名',
          place: name == '一' ? '山边' : '湖边',
          start: m - 1000,
          end: m + 60000,
          day: false,
          first: 0,
          second: 0,
          guests: [],
          owner: name == '二' ? 'guest' : 'first',
          changed: 0,
        ),
    ];
    transport.today = [];
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: TodaySources(repo: repo, verify: () async => true),
          ),
        ),
      ),
    );
    Future<void> tap(String s) async {
      await t.ensureVisible(find.text(s));
      await t.tap(find.text(s));
      await t.pumpAndSettle();
    }

    await tap('今天');
    expect(find.byType(CheckboxListTile), findsNothing);
    expect(find.text('查看冲突建议'), findsNothing);
    for (final offline in [null, false, true]) {
      transport.today = rows;
      await tap('重新核对来源');
      for (final i in [0, 1]) {
        final f = find.text('同名').at(i);
        await t.ensureVisible(f);
        await t.tap(f);
        await t.pumpAndSettle();
      }
      await tap('查看冲突建议');
      expect(find.text('三'), findsNothing);
      expect(find.textContaining('两项安排'), findsOneWidget);
      await tap('回查来源 1');
      expect(find.textContaining('山边'), findsOneWidget);
      expect(find.textContaining('湖边'), findsNothing);
      await tap('回查来源 2');
      expect(find.textContaining('湖边'), findsOneWidget);
      expect(find.textContaining('山边'), findsNothing);
      if (offline == null) {
        transport.today = [];
        await tap('家 · other');
        expect(find.textContaining('两项安排'), findsNothing);
        expect(find.textContaining('湖边'), findsNothing);
        expect(find.text('回查来源 1'), findsNothing);
        await tap('家 · first');
        continue;
      }
      transport.offline = offline;
      transport.today = rows.skip(1).toList();
      await tap('回查来源 1');
      expect(find.textContaining('两项安排'), findsNothing);
      expect(find.textContaining('山边'), findsNothing);
    }
  });
  testWidgets('同名切家隔离关闭偏好，换号丢弃迟到结果', (t) async {
    FlutterSecureStorage.setMockInitialValues({
      IdentityRepository.sessionKey: 'test',
    });
    final transport = CalendarTransport();
    addTearDown(transport.close);
    final repo = IdentityRepository(
      ApiClient(transport),
      const FlutterSecureStorage(),
    );
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TodaySources(repo: repo, verify: () async => true),
        ),
      ),
    );
    Future<void> tap(String s) async {
      await t.tap(find.text(s));
      await t.pumpAndSettle();
    }

    await tap('今天');
    await tap('关闭此类提示');
    await tap('家 · other');
    expect(find.text('恢复冲突提示'), findsNothing);
    await tap('家 · first');
    expect(find.text('恢复冲突提示'), findsOneWidget);
    transport.delay = Completer<void>();
    await tap('重新核对来源');
    IdentityRepository.sessionRevision.value++;
    transport.delay!.complete();
    await t.pumpAndSettle();
    expect(find.text('家 · first'), findsNothing);
    expect(find.text('今天'), findsOneWidget);
  });

  test('F07 半开区间、重叠与部分授权', () {
    Slot slot(int a, int b) => Slot(ref: 'p', start: a, end: b);
    final rows = mealRows(
      MealTimes(
        allowed: [slot(1, 4), slot(3, 5)],
        available: [slot(1, 2), slot(4, 5)],
      ),
      {'p': '奶奶'},
      0,
      6,
    );
    expect(rows.map((r) => r.split(' · ').last), [
      '未知',
      '空闲',
      '忙',
      '忙',
      '空闲',
      '未知',
    ]);
  });
  testWidgets('F07 同名选择、切回、迟到、断网和换号', (t) async {
    FlutterSecureStorage.setMockInitialValues({
      IdentityRepository.sessionKey: 'test',
    });
    var verified = true;
    final transport = CalendarTransport()
      ..mealMode = true
      ..guestName = "奶奶";
    addTearDown(transport.close);
    final repo = IdentityRepository(
      ApiClient(transport),
      const FlutterSecureStorage(),
    );
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: SharedCalendar(repo: repo, verify: () async => verified),
          ),
        ),
      ),
    );
    Future<void> tap(String label) async {
      final f = find.text(label).first;
      await t.pumpAndSettle();
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await tap('共享日历');

    await tap('个人视图');

    Future<void> select() async {
      await tap('为跨家聚餐挑时间');
      for (final id in ['first', 'other']) {
        await tap('参加 · 家 · $id');
        await tap('奶奶 · $id-guest');
      }
      await tap('比对忙闲');
    }

    await select();
    expect(find.textContaining('均空闲\n'), findsOneWidget);
    const preview = '核对聚餐邀请 · first-guest';
    await tap(preview);
    expect(find.textContaining('YY001'), findsOneWidget);
    await tap('取消聚餐邀请预览');
    expect(transport.writes, 0);
    transport.mealDelay = Completer();
    await tap(preview);
    await tap('家 · first');
    await tap('个人视图');
    transport.mealDelay!.complete();
    await t.pumpAndSettle();
    expect(find.textContaining('YY001'), findsNothing);
    await select();
    transport.revoked = true;
    await t.pump(const Duration(seconds: 21));
    await t.pumpAndSettle();
    expect(find.textContaining('均空闲\n'), findsNothing);
    expect(find.textContaining('待核对\n'), findsOneWidget);
    transport.mealDelay = Completer();
    await tap('比对忙闲');
    await tap('家 · first');
    await tap('个人视图');
    transport.mealDelay!.complete();
    await t.pumpAndSettle();
    expect(find.textContaining('待核对\n'), findsNothing);
    transport.offline = true;
    await select();
    expect(find.textContaining('无法核对忙闲'), findsOneWidget);
    transport.offline = false;
    await tap('联网刷新或重试');
    await select();
    transport.mealDelay = Completer();
    await tap(preview);
    IdentityRepository.sessionRevision.value++;
    transport.mealDelay!.complete();
    await t.pumpAndSettle();
    expect(find.textContaining('待核对\n'), findsNothing);
    expect(find.text('个人视图'), findsNothing);
    expect(find.textContaining('YY001'), findsNothing);
    await tap('共享日历');
    await tap('个人视图');
    await select();
    await tap(preview);
    verified = false;
    await tap('确认只发给此人');
    expect(find.textContaining('YY001'), findsNothing);
    expect(find.text('个人视图'), findsNothing);
    expect(transport.writes, 0);
  });

  testWidgets('陪同任务切家、撤权和换号丢弃迟到响应', (t) async {
    FlutterSecureStorage.setMockInitialValues({
      IdentityRepository.sessionKey: 'test',
    });

    final transport = CalendarTransport()..mealMode = true;
    addTearDown(transport.close);
    final repo = IdentityRepository(
      ApiClient(transport),
      const FlutterSecureStorage(),
    );
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: SharedCalendar(repo: repo, verify: () async => true),
          ),
        ),
      ),
    );
    Future<void> tap(String label) async {
      final f = find.text(label).first;
      await t.pumpAndSettle();
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await tap('共享日历');

    await tap('陪同任务');
    expect(find.textContaining('first门口'), findsOneWidget);
    await t.enterText(find.byKey(const ValueKey('departurePlace')), '未发地点');
    await t.pump(const Duration(seconds: 15));
    await t.pumpAndSettle();
    expect(find.text('未发地点'), findsOneWidget);
    await tap('家 · other');
    expect(find.textContaining('first门口'), findsNothing);
    await tap('陪同任务');
    expect(find.text('未发地点'), findsNothing);
    expect(find.textContaining('other门口'), findsOneWidget);
    transport.revoked = true;
    await tap('刷新陪同任务');
    expect(find.textContaining('other门口'), findsNothing);
    transport.revoked = false;
    transport.delay = Completer<void>();
    await tap('刷新陪同任务');
    IdentityRepository.sessionRevision.value++;
    await t.pump();
    transport.delay!.complete();
    await t.pumpAndSettle();
    expect(find.textContaining('other门口'), findsNothing);
    expect(find.text('共享日历'), findsOneWidget);
  });

  testWidgets('F05 切家丢弃迟到搜索，断网和换号清空', (t) async {
    FlutterSecureStorage.setMockInitialValues({
      IdentityRepository.sessionKey: 'test',
    });
    bool verified = true;
    final transport = CalendarTransport()..families = true;
    addTearDown(transport.close);
    final repo = IdentityRepository(
      ApiClient(transport),
      const FlutterSecureStorage(),
    );
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: SharedCalendar(repo: repo, verify: () async => verified),
          ),
        ),
      ),
    );
    Future<void> tap(String label) async {
      final f = find.text(label).first;
      await t.pumpAndSettle();
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await tap('共享日历');

    await tap('个人视图');
    expect(find.text('父家散步'), findsOneWidget);
    transport.revoked = true;
    await tap('联网刷新或重试');
    expect(find.text('父家散步'), findsNothing);
    expect(find.text('家 · first'), findsOneWidget);
    expect(find.text('家 · first · 1 项'), findsNothing);
    expect(find.text('家 · other · 1 项'), findsOneWidget);
    transport.revoked = false;
    await tap('家 · first');
    await t.enterText(find.byType(TextField).first, '父家');
    final pending = Completer<void>();
    transport.delay = pending;
    await tap('搜索');
    expect(transport.searches.last, '父家');
    transport.delay = null;
    await tap('家 · other');
    expect(transport.searches.last, isEmpty);
    expect(
      t.widget<TextField>(find.byType(TextField).first).controller!.text,
      isEmpty,
    );
    pending.complete();
    await t.pumpAndSettle();
    expect(find.textContaining('家 · first · 1 项'), findsNothing);
    expect(find.textContaining('我的日程 ·'), findsNothing);
    expect(find.textContaining('两项安排'), findsNothing);
    expect(find.textContaining('父家散步'), findsNothing);
    expect(find.textContaining('母家读书'), findsOneWidget);
    await tap('个人视图');
    await tap('家 · first');
    await t.enterText(find.byType(TextField).first, '父家');
    await tap('搜索');
    transport.removed = true;
    await tap('联网刷新或重试');
    await tap('联网刷新或重试');
    expect(find.text('家庭权限已变化，请重新选择范围'), findsOneWidget);
    expect(find.textContaining('母家读书'), findsNothing);
    await tap('个人视图');
    expect(find.text('父家散步'), findsNothing);
    verified = false;
    await tap('联网刷新或重试');
    expect(find.text('母家读书'), findsNothing);
    verified = true;
    transport.removed = false;
    transport.offline = true;
    await tap('联网刷新或重试');
    expect(find.textContaining('母家读书'), findsNothing);
    transport.offline = false;
    await tap('联网刷新或重试');
    expect(find.text('父家散步'), findsOneWidget);
    transport.delay = Completer<void>();
    await tap('联网刷新或重试');
    IdentityRepository.sessionRevision.value++;
    transport.delay!.complete();
    await t.pumpAndSettle();
    expect(find.text('个人视图'), findsNothing);
    expect(find.textContaining('父家散步'), findsNothing);
  });
  testWidgets('文字待办缺项、重名、修正、取消和成员变化', (t) async {
    FlutterSecureStorage.setMockInitialValues({
      IdentityRepository.sessionKey: 'test',
    });
    final transport = CalendarTransport()..guestName = '禾';
    addTearDown(transport.close);
    final repo = IdentityRepository(
      ApiClient(transport),
      const FlutterSecureStorage(),
    );
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: SharedCalendar(repo: repo, verify: () async => true),
          ),
        ),
      ),
    );
    Future<void> tap(String label) async {
      final f = find.text(label).first;
      await t.pumpAndSettle();
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await tap('共享日历');

    Future<void> draft() async {
      await tap('文字转待办');
      await t.enterText(find.byKey(const ValueKey('一句话，例如明早送孩子')), '明早送孩子');
      await tap('解析文字');
      await tap('预览待办');
      expect(find.textContaining('请核对成员编号'), findsOneWidget);
      await tap('由 禾 · guest 负责');
      await tap('写入 家事');
      final target = find.byKey(const ValueKey('对象称呼（同名请加区分）'));
      await t.enterText(target, '孩子');
      await tap('预览待办');
      expect(find.textContaining('多孩或同名'), findsOneWidget);
      await t.enterText(target, '小禾姐姐');
      await tap('预览待办');
      await tap('修正');
      await t.enterText(target, '小禾妹妹');
      await tap('预览待办');
      expect(find.textContaining('小禾妹妹'), findsOneWidget);
      expect(transport.saved, isNull);
    }

    await draft();
    await tap('取消待办');
    await draft();
    transport.guestName = '改名';
    await tap('确认写入日历');
    expect(transport.saved, isNull);
    expect(find.textContaining('成员或日历已变化'), findsOneWidget);
    await tap('联网刷新或重试');
    expect(find.textContaining('小禾妹妹'), findsNothing);
    transport.guestName = '禾';
    await tap('联网刷新或重试');
    await draft();
    await tap('确认写入日历');
    final edit = transport.saved!;
    expect(edit.events.first.key, 'hidden');
    expect(edit.events.last.guests.single.ref, 'guest');
    expect(edit.windows.single.ref, 'guest');
    expect(edit.books, '家事\n工作');
  });
  testWidgets('邀请稍后处理、撤回与迟到回执', (t) async {
    FlutterSecureStorage.setMockInitialValues({
      IdentityRepository.sessionKey: 'test',
    });
    final transport = CalendarTransport();
    addTearDown(transport.close);
    final repo = IdentityRepository(
      ApiClient(transport),
      const FlutterSecureStorage(),
    );
    var active = true;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: SharedCalendar(repo: repo, verify: () async => active),
          ),
        ),
      ),
    );
    Future<void> tap(String label) async {
      final f = find.text(label).first;
      await t.pumpAndSettle();
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await tap('共享日历');

    const check = '邀请家人参与 · 查回执';
    await tap(check);
    await tap('稍后处理');
    expect(transport.writes, 0);
    await repo.planMarker('invite.first', 'accept:one');
    await tap(check);
    expect(find.text('按原编号重试接受邀请'), findsOneWidget);
    expect(find.text('拒绝邀请'), findsNothing);
    active = false;
    await tap(check);
    expect(find.textContaining('虚构门诊'), findsNothing);
    expect(find.text('按原编号重试接受邀请'), findsNothing);
    active = true;
    await tap(check);
    await t.pump(const Duration(seconds: 21));
    await t.pumpAndSettle();
    expect(await repo.pendingOperation('invite.first'), 'accept:one');
    expect(transport.writes, 0);
    await tap(check);
    expect(find.textContaining('虚构门诊'), findsOneWidget);
    transport.granted = false;
    await t.pump(const Duration(seconds: 21));
    await t.pumpAndSettle();
    await tap(check);
    expect(find.textContaining('虚构门诊'), findsNothing);
    transport.granted = true;
    await tap(check);
    expect(find.textContaining('虚构门诊'), findsOneWidget);
    transport.delay = Completer();
    await tap(check);
    active = false;
    transport.delay!.complete();
    await t.pumpAndSettle();
    expect(find.textContaining('虚构门诊'), findsNothing);
  });
  testWidgets('共同空闲迟到结果不跨家或换号', (t) async {
    FlutterSecureStorage.setMockInitialValues({
      IdentityRepository.sessionKey: 'test',
    });
    final transport = CalendarTransport();
    addTearDown(transport.close);
    final repo = IdentityRepository(
      ApiClient(transport),
      const FlutterSecureStorage(),
    );
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: SharedCalendar(repo: repo, verify: () async => true),
          ),
        ),
      ),
    );
    Future<void> tap(String label) async {
      final f = find.text(label).first;
      await t.pumpAndSettle();
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await tap('共享日历');

    await tap('找共同空闲时间');
    await tap('后一周');
    await tap('与 远 · guest');
    await tap(t.widget<Text>(find.textContaining(' 至 ').last).data!);
    transport.delay = Completer();
    final allow = find.text('同意所选周仅分享忙闲');
    await t.ensureVisible(allow);
    await t.pumpAndSettle();
    await t.tap(allow);
    await t.tap(allow);
    await t.pump(const Duration(seconds: 21));
    transport.delay!.complete();
    await t.pumpAndSettle();
    expect(transport.writes, 1);
    transport.delay = Completer();
    await tap('核对共同空闲');
    await t.pump(const Duration(seconds: 21));
    transport.delay!.complete();
    await t.pumpAndSettle();
    expect(find.textContaining('共同空闲 ·'), findsOneWidget);
    await t.pump(const Duration(seconds: 21));
    await t.pumpAndSettle();
    expect(find.textContaining('共同空闲 ·'), findsOneWidget);
    await tap('预览个人日程');
    await tap('修改候选');
    await tap('+30 分钟');
    await t.pump(const Duration(seconds: 21));
    await t.pumpAndSettle();
    await tap('返回预览');
    expect(find.textContaining("写入日历 · 家事"), findsOneWidget);
    transport.granted = false;
    await t.pump(const Duration(seconds: 21));
    await t.pumpAndSettle();
    expect(find.textContaining('共同空闲 ·'), findsNothing);
    transport.granted = true;
    await tap('核对共同空闲');
    expect(find.textContaining('共同空闲 ·'), findsOneWidget);
    await tap('预览个人日程');
    final confirm = find.text('确认加入个人日程');
    await t.ensureVisible(confirm);
    await t.pumpAndSettle();
    transport.delay = Completer();
    await t.tap(confirm);
    await t.tap(confirm);
    await t.pumpAndSettle();
    expect(transport.writes, 2);
    FlutterSecureStorage.setMockInitialValues({
      IdentityRepository.sessionKey: 'different',
    });
    transport.delay!.complete();
    await t.pumpAndSettle();
    expect(find.textContaining('共同空闲 ·'), findsNothing);
    transport.delay = Completer();
    await tap('核对共同空闲');
    await tap('家 · other');
    transport.delay!.complete();
    await t.pumpAndSettle();
    expect(find.textContaining('共同空闲 ·'), findsNothing);
  });
  testWidgets('断线恢复核对编辑版本，切家清搜索', (t) async {
    FlutterSecureStorage.setMockInitialValues({
      IdentityRepository.sessionKey: 'test',
    });
    final transport = CalendarTransport();
    addTearDown(transport.close);
    final repo = IdentityRepository(
      ApiClient(transport),
      const FlutterSecureStorage(),
    );
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: SharedCalendar(repo: repo, verify: () async => true),
          ),
        ),
      ),
    );
    Future<void> tap(String label) async {
      final f = find.text(label).first;
      await t.pumpAndSettle();
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await tap('共享日历');
    await tap('管理日历与事项');
    await t.enterText(find.byType(TextField).at(2), '旧草稿');
    transport.offline = true;
    await tap('联网刷新或重试');
    expect(find.text('旧草稿'), findsNothing);
    transport.offline = false;
    transport.revision++;
    await tap('联网刷新或重试');
    expect(find.textContaining('旧表单'), findsOneWidget);
    await tap('管理日历与事项');
    expect(find.text('旧草稿'), findsNothing);
    await t.enterText(find.byType(TextField).first, '隐藏');
    await tap('搜索');
    expect(transport.query, '隐藏');
    expect(find.text('管理日历与事项'), findsNothing);
    await tap('家 · other');
    expect(transport.query, '');
    expect(find.text('隐藏'), findsNothing);

    await tap('管理日历与事项');
    await tap('家事');
    await t.enterText(find.byType(TextField).at(2), '散步');
    await t.enterText(find.byType(TextField).at(3), '湖边');
    await t.enterText(find.byType(TextField).at(4), '2028-02-29');
    await tap('全天（按创建地当天）');
    for (final f in [
      find.text('提前60分').first,
      find.text('提前10分').last,
      find.text('远 · guest').last,
    ]) {
      await t.pumpAndSettle();
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }
    await tap('保存事项');
    final payload = transport.saved!;
    expect(payload.owner, 'other');
    expect(payload.books, '家事\n工作');
    expect(payload.events.first.title, '会议');
    expect(payload.windows.single.ref, 'guest');
    final e = payload.events.last;
    expect(
      (e.book, e.day, e.place, e.first, e.second, e.guests.single.ref),
      ('家事', true, '湖边', 60, 10, 'guest'),
    );
    expect(e.start, DateTime(2028, 2, 29).millisecondsSinceEpoch);
    expect(e.end, DateTime(2028, 3).millisecondsSinceEpoch);
  });
}

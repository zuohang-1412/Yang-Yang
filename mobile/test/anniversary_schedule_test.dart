import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/account_storage.dart';
import 'package:yangyang/features/anniversary.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const annual = SpecialDay('first', '纸船日', '2020-01-01', 0, minute: 540);
  test('时光按周年过滤，起始日前不出现，搜索只匹配名称和日期', () {
    expect(annual.matches(DateTime(2019), ''), isFalse);
    expect(annual.matches(DateTime(2026), '纸船'), isTrue);
    expect(annual.matches(DateTime(2026, 1, 2), ''), isFalse);
    expect(annual.matches(null, 'first'), isFalse);
    expect(annual.matches(null, '2020-01'), isTrue);
    const leap = SpecialDay('b', '毕业日', '2024-02-29', null);
    expect(leap.matches(DateTime(2027, 2, 28), ''), isTrue);
    expect(leap.matches(DateTime(2028, 2, 28), ''), isFalse);
    expect(leap.matches(DateTime(2028, 2, 29), ''), isTrue);
  });
  test('纪念日当天按所选时间，每年重复，今天已过则排明年', () {
    final before = DateTime(2026, 1, 1, 8, 59);
    final due = DateTime(2026, 1, 1, 9);
    expect(anniversaryWindow(annual.date, 0, before), '2026-01-01');
    expect(nextAnniversaryAlert(annual, before), due);
    expect(nextAnniversaryAlert(annual, due), DateTime(2027, 1, 1, 9));
    expect(planAnniversaryAlerts([annual], before).single, (
      time: due,
      yearly: true,
    ));
    expect(SpecialDay.parse(annual.toJson()).minute, 540);
    expect(
      () => SpecialDay.parse({...annual.toJson(), 'minute': 1440}),
      throwsFormatException,
    );
  });
  test('跨年提前，未来才开始的纪念日不提前到今年，闰日按自然日变化', () {
    const january = SpecialDay('first', '相识日', '2020-01-01', 7, minute: 439);
    expect(
      nextAnniversaryAlert(january, DateTime(2026, 12, 24)),
      DateTime(2026, 12, 25, 7, 19),
    );
    expect(
      nextAnniversaryAlert(january, DateTime(2026, 12, 30)),
      DateTime(2027, 12, 25, 7, 19),
    );
    const future = SpecialDay('new', '开学日', '2030-01-02', 7, minute: 540);
    final later = planAnniversaryAlerts([future], DateTime(2026));
    expect(later.first.time, DateTime(2029, 12, 26, 9));
    expect(later.first.yearly, isFalse);
    const leap = SpecialDay('b', '纪念日', '2024-02-29', 1, minute: 622);
    final plan = planAnniversaryAlerts([leap], DateTime(2026));
    expect(plan.map((e) => e.time), [
      DateTime(2026, 2, 27, 10, 22),
      DateTime(2027, 2, 27, 10, 22),
      DateTime(2028, 2, 28, 10, 22),
      DateTime(2029, 2, 27, 10, 22),
    ]);
    expect(plan.any((e) => e.yearly), isFalse);
    const march = SpecialDay('c', '旅行', '2021-03-01', 1, minute: 540);
    expect(
      planAnniversaryAlerts([march], DateTime(2027))[1].time,
      DateTime(2028, 2, 29, 9),
    );
  });
  test('同一时刻合并，未开启及旧记录不新增定时通知', () {
    const old = SpecialDay('old', '领证日', '2021-01-02', 1);
    const silent = SpecialDay('silent', '不提醒', '2020-01-01', null);
    const another = SpecialDay('next', '别的事', '2021-01-02', 1, minute: 540);
    expect(planAnniversaryAlerts([old, silent], DateTime(2026)), isEmpty);
    expect(
      planAnniversaryAlerts([annual, another], DateTime(2026)),
      hasLength(1),
    );
  });
  if (!serverRecordsEnabled) return;
  testWidgets('iOS 拒绝授权不误报，不传名称，改期与删除保留同日其他提醒，退出清理', (t) async {
    const channel = MethodChannel('yangyang/reminders');
    final messenger = t.binding.defaultBinaryMessenger;
    final pending = <String, int>{};
    var requests = 0, writes = 0;
    var allowed = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'request':
          requests++;
          return allowed;
        case 'authorized':
          return allowed;
        case 'anniversaryReminders':
          return pending;
        case 'clearAnniversaries':
          pending.clear();
          return null;
        case 'setAnniversary':
          final args = call.arguments as Map;
          expect(args['id'], matches(RegExp(r'^[a-f0-9]{64}$')));
          expect(args.toString(), isNot(contains('纸船')));
          expect(args.toString(), isNot(contains('fixture')));
          if (args['dueMs'] == 0) {
            pending.remove(args['id']);
          } else {
            pending[args['id']] = args['dueMs'];
          }
          writes++;
          return true;
        default:
          throw StateError(call.method);
      }
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    Future<String?> sync(List<SpecialDay> dates, {bool request = false}) =>
        syncAnniversaryAlerts(
          'fixture',
          verify: () async => true,
          read: (_) async => dates,
          requestPermission: request,
          clock: () => DateTime(2026),
        );
    expect(await sync([]), isNull);
    expect(requests, 0);
    expect(await sync([annual], request: true), contains('允许'));
    expect(requests, 1);
    expect(pending, isEmpty);
    allowed = true;
    const other = SpecialDay('other', '不会受影响', '2021-01-01', 0, minute: 550);
    const moved = SpecialDay('first', '纸船日', '2020-01-02', 0, minute: 540);
    expect(await sync([annual, other]), isNull);
    expect(await sync([annual, other]), isNull);
    expect(writes, 2);
    expect(await sync([moved, other]), isNull);
    expect(
      pending.values,
      unorderedEquals([
        DateTime(2026, 1, 2, 9).millisecondsSinceEpoch,
        DateTime(2026, 1, 1, 9, 10).millisecondsSinceEpoch,
      ]),
    );
    expect(await sync([other]), isNull);
    expect(pending, hasLength(1));
    IdentityRepository.sessionRevision.value++;
    await t.pump();
    expect(pending, isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
}

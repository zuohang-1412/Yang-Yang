import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/course_schedule.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/features/reminders.dart' show alerts;

class _Repo extends Fake implements IdentityRepository {
  @override
  Future<T> authenticatedOwner<T>(
    String owner,
    Future<T> Function(ApiClient, String) operation,
  ) async => const Timetable(
    packs: [],
    slots: [
      ScheduledSlot(
        course: '',
        title: '合唱',
        slot: '2035-02-01 00:10',
        end: '2035-02-01',
        alert: true,
        state: 'planned',
      ),
    ],
  ) as T;
}

void main() {
  test('课前十五分钟按北京时间跨日', () {
    expect(
      courseDue('2035-02-01 00:10'),
      DateTime.utc(2035, 1, 31, 15, 55).millisecondsSinceEpoch,
    );
  });
  testWidgets('清理延迟未响的旧闹钟，未授权不显示已安排', (t) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final cleared = <String>[];
    messenger.setMockMethodCallHandler(alerts, (call) async {
      switch (call.method) {
        case 'courseRegistrations':
          return {'late': 1};
        case 'courseReminders':
          return <String, int>{};
        case 'authorized':
          return false;
        case 'setCourse':
          expect(call.arguments['dueMs'], 0);
          cleared.add(call.arguments['id'] as String);
          return true;
        default:
          fail(call.method);
      }
    });
    addTearDown(() => messenger.setMockMethodCallHandler(alerts, null));
    await t.pumpWidget(MaterialApp(home: CourseSchedule(_Repo(), 'owner')));
    await t.pumpAndSettle();
    expect(cleared, contains('late'));
    expect(find.textContaining('未获通知权限'), findsOneWidget);
    expect(find.textContaining('本机已安排'), findsNothing);
  });
}

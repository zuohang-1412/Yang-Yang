import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/features/reminders.dart';

import 'calendar_widget_test.dart' show CalendarTransport;

class _Repo extends IdentityRepository {
  _Repo(ApiClient api) : super(api, const FlutterSecureStorage());
  @override
  Future<String?> diaryOwner() async => 'fiction';
}

class _Calendar extends CalendarTransport {
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (path == '/v1/me') return {'yangyangId': 'fiction', 'nickname': '禾'};
    if (path != '/v1/calendar/read') throw StateError('unexpected request');
    return super.send(method, path, body: body, token: token);
  }
}

void main() {
  testWidgets('单家确认不串同名家庭，名单版本变化或家庭移除即清除', (t) async {
    FlutterSecureStorage.setMockInitialValues({
      IdentityRepository.sessionKey: 'test',
    });
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final link = _Calendar()..families = true;
    addTearDown(link.close);
    final now = DateTime.now();
    draftClock = () => DateTime(now.year, now.month, now.day, 8);
    addTearDown(() => draftClock = DateTime.now);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(body: ReminderBell('fiction', _Repo(ApiClient(link)))),
      ),
    );
    await t.pumpAndSettle();
    Future<void> tap(Finder f) async {
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await tap(find.byTooltip('提醒与免打扰'));
    await tap(find.byTooltip('条件草稿'));
    final choose = find.text('早晨仅本次核对可见家庭');
    await tap(choose);
    await tap(find.textContaining('1. 家 · first'));
    expect(find.textContaining('父家散步'), findsOneWidget);
    expect(find.textContaining('母家读书'), findsNothing);
    await tap(choose);
    expect(find.textContaining('父家散步'), findsNothing);
    await tap(find.textContaining('2. 家 · other'));
    expect(find.textContaining('母家读书'), findsOneWidget);
    expect(find.textContaining('父家散步'), findsNothing);
    link.revision++;
    await t.pump(const Duration(seconds: 3));
    await t.pumpAndSettle();
    expect(find.textContaining('母家读书'), findsNothing);
    await tap(choose);
    link.removed = true;
    await tap(find.textContaining('1. 家 · first'));
    expect(find.textContaining('无法核实'), findsOneWidget);
    expect(find.textContaining('母家读书'), findsNothing);
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpAndSettle();
  });
}

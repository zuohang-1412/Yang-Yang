import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/features/reminders.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/diary.dart';

class LocalRepo extends IdentityRepository {
  LocalRepo() : super(ApiClient(Transport()), const FlutterSecureStorage());
  String? owner = 'fixture';
  @override
  Future<String?> diaryOwner() async => owner;
}

void main() {
  testWidgets('改期写失败、撤销竞争、失活草稿与迟到确认', (t) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final key = letterScope('fixture', null, null);
    final original = jsonEncode([
      {'id': 'a', 'day': '2028-01-01', 'body': '虚构甲', 'state': '封存'},
    ]);
    FlutterSecureStorage.setMockInitialValues({key: original});
    bool fail = true, live = true;
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          letterRepository.overrideWithValue(null),
          letterClock.overrideWithValue(() => DateTime(2028, 1, 1)),
          letterWrite.overrideWithValue((k, v) async {
            if (fail) throw StateError('模拟失败');
            await vault.write(key: k, value: v);
          }),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: FutureLetters(
                key: const ValueKey('fixture'),
                owner: 'fixture',
                current: () => live,
              ),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    Future<void> hit(String label) async {
      final f = find.text(label);
      await t.ensureVisible(f);
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await hit('留一封未来的信');
    await t.enterText(find.byKey(const Key('letter-body')), '虚构草稿');
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await t.pumpAndSettle();
    expect(find.text('虚构草稿'), findsNothing);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await hit('留一封未来的信');
    expect(find.text('虚构草稿'), findsOneWidget);
    await hit('改期');
    final picker = t.widget<DatePickerDialog>(find.byType(DatePickerDialog));
    expect(picker.firstDate, DateTime(2028, 1, 2));
    expect(picker.initialEntryMode, DatePickerEntryMode.calendarOnly);
    await hit('确定');
    expect(find.text('2028年1月2日'), findsOneWidget);
    await hit('确认改期');
    expect(await vault.read(key: key), original);
    fail = false;
    await hit('重新核对信封');
    await hit('取消改期');
    await hit('撤销信件');
    final changed = original.replaceAll('2028-01-01', '2028-01-03');
    await vault.write(key: key, value: changed);
    await hit('确认撤销第1封并清除正文');
    expect(await vault.read(key: key), changed);
    expect(find.text('信封已更新，请重新核对'), findsOneWidget);
    final callback = t
        .widget<FilledButton>(find.widgetWithText(FilledButton, '封存信件'))
        .onPressed!;
    live = false;
    callback();
    await t.pumpAndSettle();
    expect(await vault.read(key: key), changed);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('未授权通知，首页跨日、恢复前台与离线重建核对同一提示', (t) async {
    final repo = LocalRepo();
    var now = DateTime(2028, 2, 28, 23, 59);
    FlutterSecureStorage.setMockInitialValues({
      letterScope('fixture', null, null): jsonEncode([
        {'day': '2028-02-29', 'state': '封存', 'body': '虚构正文'},
      ]),
    });
    Future<void> start() async {
      await t.pumpWidget(
        ProviderScope(
          overrides: [
            letterRepository.overrideWithValue(null),
            letterClock.overrideWithValue(() => now),
          ],
          child: MaterialApp(
            home: Scaffold(body: ReminderBell('fixture', repo)),
          ),
        ),
      );
      await t.pumpAndSettle();
    }

    bool badge() => t.widget<Badge>(find.byType(Badge)).isLabelVisible;
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await start();
    expect(badge(), false);
    now = DateTime(2028, 2, 29);
    await t.pump(const Duration(minutes: 1));
    await t.pumpAndSettle();
    expect(badge(), true);
    await t.pump(const Duration(minutes: 1));
    await t.pumpAndSettle();
    expect(find.byType(Badge), findsOneWidget);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await t.pump();
    expect(badge(), false);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(badge(), true);
    await t.pumpWidget(const SizedBox());
    await start();
    expect(badge(), true);
    repo.owner = 'other';
    letterChanges.value++;
    await t.pumpAndSettle();
    expect(badge(), false);
    expect(find.text('虚构正文'), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  TestWidgetsFlutterBinding.ensureInitialized();
  test('严格本地日期与闰日', () {
    final today = DateTime(2028, 2, 28, 23, 59);
    for (final d in [
      '2028-02-28',
      '2028-02-27',
      '2029-02-29',
      '2028-02-30',
      '2028-2-29',
      '2028-13-01',
      '',
    ]) {
      expect(futureDay(d, today), isFalse);
    }
    expect(futureDay('2028-02-29', today), isTrue);
    expect(futureDay('2029-01-01', DateTime(2028, 12, 31)), isTrue);
  });
  test('离线重读只提示本人未拆到期信，不重复创建提醒', () async {
    final key = letterScope('fixture', null, null);
    FlutterSecureStorage.setMockInitialValues({
      key: jsonEncode([
        for (final state in ['已撤回', '已拆阅', '封存'])
          {'state': state, 'day': state == '封存' ? '2028-02-29' : '2028-02-27'},
      ]),
    });
    expect(
      await lettersDue(null, 'fixture', DateTime(2028, 2, 28, 23, 59)),
      isFalse,
    );
    for (var i = 0; i < 2; i++) {
      expect(await lettersDue(null, 'fixture', DateTime(2028, 2, 29)), isTrue);
      expect(await lettersDue(null, 'other', DateTime(2028, 3)), isFalse);
    }
  });
  testWidgets('本机信件每次拆阅都要确认，收起后不显示正文', (t) async {
    FlutterSecureStorage.setMockInitialValues({
      letterScope('fixture', null, null): jsonEncode([
        {'id': 'a', 'day': '2028-02-29', 'body': '虚构乙', 'state': '封存'},
      ]),
    });
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          letterRepository.overrideWithValue(null),
          letterClock.overrideWithValue(() => DateTime(2028, 2, 29)),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: FutureLetters(
                key: const Key('fixture'),
                owner: 'fixture',
                current: () => true,
                expandedInitially: true,
              ),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    Future<void> hit(String label) async {
      final f = find.text(label);
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    for (var i = 0; i < 2; i++) {
      await hit('拆阅');
      expect(find.text('虚构乙'), findsNothing);
      await hit('确认本人拆阅');
      expect(find.text('虚构乙'), findsOneWidget);
      await hit('收起信纸');
      expect(find.text('虚构乙'), findsNothing);
    }
    await t.pumpWidget(const SizedBox());
  });
}

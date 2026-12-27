import 'package:yangyang/features/reminders.dart' show ReminderBell;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/app/design.dart';
import 'package:yangyang/features/diary.dart';

import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Letters extends Fake implements Transport {
  bool offline = false;
  int conflicts = 0;
  final commands = <LetterCommand>[];
  final rows = <String, LetterInfo>{};

  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) throw StateError('offline');
    expectSync(token, 'fixture-token');
    expectSync(path, '/v1/me/letters');
    if (method == 'GET') {
      return LetterList(items: rows.values.toList()).toJson();
    }
    return changePrivateLetter(LetterCommand.fromJson(body!)).toJson();
  }

  LetterResult changePrivateLetter(LetterCommand body) {
    final old = rows[body.letter];
    if (body.version != (old?.version ?? 0)) {
      conflicts++;
      throw StateError('record_changed');
    }
    expectSync(body.version, old?.version ?? 0);
    commands.add(body);
    final item = LetterInfo(
      letter: body.letter,
      version: body.version + 1,
      day: body.day.isEmpty ? old!.day : body.day,
      opensMs: body.opensMs == 0 ? old!.opensMs : body.opensMs,
      state: switch (body.action) {
        'open' => 'opened',
        'withdraw' => 'withdrawn',
        _ => 'sealed',
      },
    );
    rows[body.letter] = item;
    return LetterResult(item: item, body: body.action == 'open' ? '虚构正文' : '');
  }
}

class _Owner extends Fake implements IdentityRepository {
  String owner = 'fixture';
  @override
  Future<String?> diaryOwner() async => owner;
  final api = _Letters();
  @override
  Future<T> authenticatedOwner<T>(
    String owner,
    Future<T> Function(ApiClient, String) operation,
  ) {
    expectSync(owner, 'fixture');
    return operation(ApiClient(api), 'fixture-token');
  }
}

LetterInfo sample([int version = 1]) => LetterInfo(
  letter: 'a',
  version: version,
  day: version == 1 ? '2028-02-29' : '2028-03-01',
  opensMs: DateTime(2028, 2, 28 + version).millisecondsSinceEpoch,
  state: 'sealed',
);
void main() {
  testWidgets('账号铃铛跨日恢复和重连仅提示一次，换号失效', (t) async {
    FlutterSecureStorage.setMockInitialValues({});
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final repo = _Owner();
    var now = DateTime(2028, 2, 28, 23, 59);
    repo.api.rows['a'] = sample();
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          letterRepository.overrideWithValue(repo),
          letterClock.overrideWithValue(() => now),
        ],
        child: MaterialApp(home: Scaffold(body: ReminderBell('fixture', repo))),
      ),
    );
    await t.pumpAndSettle();
    bool badge() => t.widget<Badge>(find.byType(Badge)).isLabelVisible;
    expect(badge(), isFalse);
    now = DateTime(2028, 2, 29);
    await t.pump(const Duration(minutes: 1));
    await t.pumpAndSettle();
    expect(badge(), isTrue);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await t.pump();
    expect(badge(), isFalse);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pump();
    await t.pumpAndSettle();
    expect(badge(), isTrue);
    for (final offline in [true, false, false]) {
      repo.api.offline = offline;
      letterChanges.value++;
      await t.pumpAndSettle();
      expect(badge(), !offline);
      expect(find.byType(Badge), findsOneWidget);
    }
    repo.owner = 'other';
    letterChanges.value++;
    await t.pumpAndSettle();
    expect(badge(), isFalse);
    expect(repo.api.commands, isEmpty);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets('账号改期失败和撤销版本竞争后重新读取，不执行旧确认', (t) async {
    FlutterSecureStorage.setMockInitialValues({});
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final repo = _Owner();
    repo.api.rows['a'] = sample();
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          letterRepository.overrideWithValue(repo),
          letterClock.overrideWithValue(() => DateTime(2028, 2, 28)),
        ],
        child: MaterialApp(
          theme: yangTheme(),
          home: Scaffold(
            body: SingleChildScrollView(
              child: FutureLetters(
                key: const Key('a'),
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
      final f = find.text(label).last;
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await hit('改期');
    await hit('确定');
    repo.api.offline = true;
    await hit('确认改期');
    expect(repo.api.rows['a']!.version, 1);
    expect(find.textContaining('第1封'), findsNothing);
    repo.api.offline = false;
    await hit('重新核对信封');
    expect(find.text('确认改期'), findsNothing);
    await hit('撤销信件');
    repo.api.rows['a'] = sample(2);
    await hit('确认撤销第1封并清除正文');
    expect(repo.api.conflicts, 1);
    await hit('重新核对信封');
    expect(find.text('确认撤销第1封并清除正文'), findsNothing);
    expect(find.text('2028年3月1日'), findsOneWidget);
    expect(repo.api.commands, isEmpty);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('时光信件原地筛选拆信日期和信封状态，不自动展开写信或搜索正文', (t) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    FlutterSecureStorage.setMockInitialValues({});
    final repo = _Owner();
    final today = DateTime(2028, 2, 28);
    final opens = DateTime(2028, 2, 29);
    repo.api.rows['sample'] = LetterInfo(
      letter: 'sample',
      version: 1,
      day: '2028-02-29',
      opensMs: opens.millisecondsSinceEpoch,
      state: 'sealed',
    );
    DateTime? day = today;
    var query = '';
    late StateSetter update;
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          letterClock.overrideWithValue(() => today),
          letterRepository.overrideWithValue(repo),
        ],
        child: MaterialApp(
          theme: yangTheme(),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (ctx, change) {
                update = change;
                return SingleChildScrollView(
                  child: FutureLetters(
                    key: const ValueKey('inline'),
                    owner: 'fixture',
                    current: () => true,
                    timeline: (
                      day: day,
                      query: query,
                      showAll: () => change(() => day = null),
                      onScheduled: (d) => change(() => day = d),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('这一天没有要拆的信'), findsOneWidget);
    expect(find.byKey(const Key('letter-body')), findsNothing);
    await t.tap(find.text('查看所有日期'));
    await t.pumpAndSettle();
    expect(find.text('第1封 · 封存'), findsOneWidget);
    expect(find.text('拆阅'), findsNothing);
    await t.tap(find.text('第1封 · 封存'));
    await t.pumpAndSettle();
    expect(find.text('未来的信详情'), findsOneWidget);
    expect(find.text('拆阅'), findsNothing);
    expect(t.getCenter(find.text('改期')).dy, t.getCenter(find.text('撤销信件')).dy);
    await t.tap(find.text('撤销信件'));
    await t.pumpAndSettle();
    expect(find.textContaining('无法恢复'), findsOneWidget);
    await t.tap(find.text('取消'));
    await t.pumpAndSettle();
    await t.pageBack();
    await t.pumpAndSettle();
    expect(find.text('虚构正文'), findsNothing);
    update(() {
      day = opens;
      query = '虚构正文';
    });
    await t.pumpAndSettle();
    expect(find.text('第1封 · 封存'), findsNothing);
    update(() => query = '封存');
    await t.pumpAndSettle();
    expect(find.text('第1封 · 封存'), findsOneWidget);
    expect(repo.api.commands, isEmpty);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('账号信封从明天起可选，独立改期，确认后才读正文，退后台隐藏', (t) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    FlutterSecureStorage.setMockInitialValues({});
    var now = DateTime(2028, 2, 28, 23, 58);
    final repo = _Owner();
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          letterClock.overrideWithValue(() => now),
          letterRepository.overrideWithValue(repo),
        ],
        child: MaterialApp(
          theme: yangTheme(),
          home: Scaffold(
            body: SingleChildScrollView(
              child: FutureLetters(
                key: const ValueKey('fixture'),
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
      final target = find.text(label).last;
      await t.ensureVisible(target);
      await t.pumpAndSettle();
      await t.tap(target);
      await t.pumpAndSettle();
    }

    expect(find.byType(TextField), findsOneWidget);
    expect(find.textContaining('YYYY'), findsNothing);
    await t.enterText(find.byKey(const Key('letter-body')), '虚构正文');
    await hit('选择拆信日期');
    final picker = t.widget<DatePickerDialog>(find.byType(DatePickerDialog));
    expect(picker.firstDate, DateTime(2028, 2, 29));
    expect(picker.initialEntryMode, DatePickerEntryMode.calendarOnly);
    await hit('确定');
    await hit('封存信件');
    final sealed = repo.api.commands.single;
    expect(sealed.day, '2028-02-29');
    expect(sealed.opensMs, DateTime(2028, 2, 29).millisecondsSinceEpoch);
    expect(sealed.body, '虚构正文');
    expect(find.text('虚构正文'), findsNothing);
    expect(find.textContaining(sealed.letter), findsNothing);
    expect(find.text('拆阅'), findsNothing);
    await hit('改期');
    await hit('取消');
    expect(repo.api.commands, hasLength(1));
    await hit('改期');
    await t.tap(find.byIcon(Icons.chevron_right).last);
    await t.pumpAndSettle();
    await hit('1');
    await hit('确定');
    await hit('确认改期');
    final changed = repo.api.commands.last;
    expect(changed.action, 'reschedule');
    expect(changed.day, '2028-03-01');
    expect(changed.body, isEmpty);
    expect(find.text('2028年3月1日'), findsOneWidget);
    await hit('撤销信件');
    await hit('取消');
    expect(repo.api.commands, hasLength(2));
    await t.enterText(find.byKey(const Key('letter-body')), '虚构第二封');
    await hit('选择拆信日期');
    await hit('确定');
    await hit('封存信件');
    final withdraw = find.text('撤销信件').first;
    await t.ensureVisible(withdraw);
    await t.tap(withdraw);
    await t.pumpAndSettle();
    await hit('确认撤销第2封并清除正文');
    expect(repo.api.commands.last.action, 'withdraw');
    expect(repo.api.commands.last.body, isEmpty);
    expect(find.textContaining('已撤回'), findsOneWidget);
    expect(find.text('虚构第二封'), findsNothing);
    now = DateTime(2028, 3, 1);
    await t.pump(const Duration(seconds: 15));
    await t.pumpAndSettle();
    expect(await lettersDue(repo, 'fixture', now), isTrue);
    await hit('拆阅');
    expect(find.text('虚构正文'), findsNothing);
    await hit('确认本人拆阅');
    expect(repo.api.commands.last.action, 'open');
    expect(find.text('虚构正文'), findsOneWidget);
    await hit('收起信纸');
    expect(await lettersDue(repo, 'fixture', now), isFalse);
    await hit('拆阅');
    expect(find.text('虚构正文'), findsNothing);
    await hit('确认本人拆阅');
    expect(repo.api.commands.where((e) => e.action == 'open'), hasLength(2));
    expect(find.text('虚构正文'), findsOneWidget);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await t.pumpAndSettle();
    expect(find.text('虚构正文'), findsNothing);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpWidget(const SizedBox());
  });
}

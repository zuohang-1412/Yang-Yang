import 'dart:convert';
import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/reminders.dart' show vault;

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/features/recurring.dart';
import 'package:yangyang/features/repeat_page.dart';

const task = ChoreCard(
  key: 'k',
  partner: ChorePeer(
    link: WorkReader(
      publicId: 'p',
      nickname: '虚构',
      family: 'f',
      home: 'h',
      roster: 1,
      childMember: 'c',
      parentMember: 'a',
      authorization: 'granted',
      verification: 1,
    ),
    name: '虚构',
    asChild: true,
  ),
  title: '浇花',
  state: 'accept',
  mine: false,
);

class _Repo extends Fake implements IdentityRepository {
  bool offline = false, authorized = true;
  String owner = 'first';
  Completer<void>? hold;
  bool connected = true;
  @override
  Future<String?> diaryOwner() async => owner;
  @override
  Future<T> authenticatedOwner<T>(
    String owner,
    Future<T> Function(ApiClient, String) operation,
  ) async {
    await hold?.future;
    if (!connected) throw StateError('offline');
    if (T == Calendars) return const Calendars(items: []) as T;
    if (offline) throw StateError('offline');
    return AllowanceBoard(
      stars: 0,
      memories: [],
      choices: [],
      tasks: authorized ? [task] : [],
      entries: [],
    ) as T;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('已接受家务核权，断网、撤权和换号不提醒，重试合并', () async {
    final repo = _Repo();
    final now = DateTime.now().toUtc();
    final plan = RepeatPlan(
      '',
      choreSource(task),
      '每周',
      'UTC',
      DateTime.utc(now.year, now.month, now.day, now.hour, now.minute),
      true,
    );
    FlutterSecureStorage.setMockInitialValues({
      'repeat.v1.first': jsonEncode({'a': plan, 'b': plan}),
    });
    Future<List<String>> read() => repeatSignals(repo, 'first');
    expect(await read(), hasLength(1));
    repo.offline = true;
    expect(await read(), isEmpty);
    repo.offline = false;
    expect(await read(), hasLength(1));
    repo.authorized = false;
    expect(await read(), isEmpty);
    repo.authorized = true;
    repo.owner = 'second';
    expect(await read(), isEmpty);
  });
  test('更改本次时按瞬间核对，跳过不算，末次仍可编辑', () {
    final a = RepeatPlan(
      '甲',
      '',
      '每年',
      'Asia/Shanghai',
      DateTime.utc(2088, 1, 1, 8),
      true,
    );
    final b = RepeatPlan('乙', '', '每年', 'UTC', DateTime.utc(2088), true);
    expect(reminderSlots([a, b]), hasLength(12));
    expect(
      reminderSlots([a.change(0, null), b.change(0, null)]),
      hasLength(11),
    );
    expect(reminderSlots([a.change(0, a.wall(1))]), hasLength(11));
    expect(parseWall('2099-01-01 08:00', lastYear: 2100), a.wall(11));
  });

  testWidgets('家务复核失败时清空旧标题，失权和迟到响应不能恢复', (t) async {
    FlutterSecureStorage.setMockInitialValues({});
    final repo = _Repo();
    await t.pumpWidget(
      MaterialApp(home: RepeatPage(repo, source: choreSource(task))),
    );
    await t.pumpAndSettle();
    expect(find.text('家务 · 浇花'), findsOneWidget);
    repo.offline = true;
    await t.tap(find.text('重新核对'));
    await t.pumpAndSettle();
    expect(find.textContaining('浇花'), findsNothing);
    repo.offline = false;
    repo.authorized = false;
    await t.tap(find.text('重新核对'));
    await t.pumpAndSettle();
    expect(find.textContaining('浇花'), findsNothing);
    repo.authorized = true;
    repo.hold = Completer<void>();
    await t.tap(find.text('重新核对'));
    await t.pump();
    repo.owner = 'second';
    repo.hold!.complete();
    await t.pumpAndSettle();
    expect(find.textContaining('浇花'), findsNothing);
    await t.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('同一农历生日跨时区重复，离线保存不写，重试由本人决定保留', (t) async {
    t.view.physicalSize = const Size(1200, 4000);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final repo = _Repo();
    final a = RepeatPlan(
      '虚构甲',
      '',
      '农历每年',
      'Asia/Tokyo',
      DateTime.utc(2025, 7, 25, 10),
      true,
    );
    const key = 'repeat.v1.first';
    final raw = jsonEncode({'a': a});
    FlutterSecureStorage.setMockInitialValues({key: raw});
    await t.pumpWidget(MaterialApp(home: RepeatPage(repo)));
    await t.pumpAndSettle();
    Future<void> tap(String label) async {
      await t.tap(find.text(label));
      await t.pumpAndSettle();
    }

    await t.enterText(find.byType(TextField).first, '虚构乙');
    await t.enterText(find.byType(TextField).last, '2025-07-25 09:00');
    await tap('农历每年');
    await tap('每次到点提醒');
    await tap('预览日期和提醒');
    expect(find.textContaining('提醒重合'), findsWidgets);
    repo.connected = false;
    await tap('仍保留这组');
    expect(await vault.read(key: key), raw);
    repo.connected = true;
    await tap('重新核对');
    await tap('仍保留这组');
    expect(jsonDecode((await vault.read(key: key))!), hasLength(2));
    await t.pumpWidget(const SizedBox.shrink());
  });
}

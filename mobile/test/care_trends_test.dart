import 'package:yangyang/features/diary_store.dart'
    show createLocalRecordFixture;

import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:yangyang/features/reminders.dart' show ReminderRule, vault;
import 'package:yangyang/api/transport.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/care_trends.dart';

class _Preference implements IdentityRepository {
  final pending = Completer<bool>();
  bool hidden = false;
  bool delayed = true;
  @override
  Future<String?> diaryOwner() async => 'fictional';
  @override
  Future<bool> hideForecast(String owner, {bool? value}) async {
    if (delayed) {
      delayed = false;
      return pending.future;
    }
    return hidden = value ?? hidden;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const child = (
  storyRef: 'child',
  target: 'home/child/auth',
  label: '豆豆',
  version: 1,
);

class _History extends Transport {
  int reads = 0;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    reads++;
    if (path.endsWith('/feed-history')) {
      final at = DateTime.now().toUtc().toIso8601String();
      return FeedHistory(
        items: [
          FeedEntry(
            occurred: at,
            amount: 90,
            unit: '毫升',
            note: '',
            feeder: '',
            id: 'sample',
            recorded: at,
            author: '甲',
            mergedInto: '',
          ),
        ],
        conflict: '',
      ).toJson();
    }
    return {'history': [], 'conflict': false, 'items': []};
  }
}

class _Owner extends IdentityRepository {
  _Owner(_History link) : super(ApiClient(link), vault);
  @override
  Future<String?> diaryOwner() async => 'fictional';
  @override
  Future<List<LetterChild>> letterChildren(String owner, int revision) async =>
      [child];
}

void main() {
  testWidgets('R03 同一日切换隐藏，实记统计、手设提醒及开关保持原样', (t) async {
    final dir = createLocalRecordFixture();
    addTearDown(() => dir.deleteSync(recursive: true));
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (call) async => dir.path,
    );
    const key = 'reminders.v1.fictional';
    final reminder = jsonEncode({
      'rules': [
        ReminderRule(),
        ReminderRule()
          ..enabled = true
          ..personal = true
          ..check = 590
          ..interval = 120,
        ReminderRule(),
      ],
      'history': ['虚构交接提醒'],
      'seen': [],
    });
    FlutterSecureStorage.setMockInitialValues({
      key: reminder,
      IdentityRepository.sessionKey: 'fixture',
    });
    final link = _History();
    addTearDown(link.close);
    await t.pumpWidget(
      MaterialApp(home: CareTrends(_Owner(link), 'fictional', child)),
    );
    await t.pumpAndSettle();
    Future<void> check(bool hidden) async {
      expect(find.text('喂养 · 1 次'), findsOneWidget);
      expect(find.text('90 毫升'), findsOneWidget);
      expect(find.textContaining('手录 · 90'), findsOneWidget);
      expect(
        find.textContaining('下次提醒'),
        hidden ? findsNothing : findsOneWidget,
      );
      expect(await vault.read(key: key), reminder);
    }

    await check(false);
    for (final hidden in [true, false]) {
      await t.tap(find.text('隐藏作息预测'));
      await t.pumpAndSettle();
      await t.pump(const Duration(seconds: 6));
      await t.pumpAndSettle();
      await check(hidden);
      expect(link.reads, 3);
    }
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('交接偏好慢回包不恢复已隐藏的预测或占位', (t) async {
    final repo = _Preference();
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              Forecast(repo, const [], '交接'),
              Forecast(repo, const [], '喂养', controls: true),
            ],
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.textContaining('样本不足'), findsOneWidget);
    await t.tap(find.text('隐藏作息预测'));
    await t.pumpAndSettle();
    repo.pending.complete(false);
    await t.pumpAndSettle();
    expect(find.textContaining('样本不足'), findsNothing);
    expect(find.textContaining('下次提醒'), findsNothing);
    await t.tap(find.text('隐藏作息预测'));
    await t.pumpAndSettle();
    expect(find.textContaining('样本不足'), findsNWidgets(2));
  });

  test('周一跨年与闰月，跨日睡眠分段', () {
    expect(periodStart(DateTime(2025, 1, 1), 1), DateTime(2024, 12, 30));
    expect(step(DateTime(2024, 2), 2, 1), DateTime(2024, 3));
    final s = Fact(
      DateTime(2024, 2, 29, 23),
      '睡眠',
      end: DateTime(2024, 3, 1, 2),
    );
    expect(s.minutes(DateTime(2024, 2, 29), DateTime(2024, 3)), 60);
    expect(s.minutes(DateTime(2024, 3), DateTime(2024, 4)), 120);
  });
  test('夜奶边界与不足三个不同时间不推算', () {
    final d = DateTime(2026, 1, 1);
    expect(Fact(d, '喂养', unit: '克').night, isFalse);
    expect(Fact(d, '喂养', unit: '分钟').night, isTrue);
    for (final h in [0, 5, 6, 21, 22, 23]) {
      expect(
        Fact(d.add(Duration(hours: h)), '喂养', unit: '毫升').night,
        [0, 5, 22, 23].contains(h),
      );
    }
    expect(estimate([d, d, d.add(const Duration(hours: 2))]), isNull);
    expect(
      estimate([
        d,
        d.add(const Duration(hours: 2)),
        d.add(const Duration(hours: 4)),
      ]),
      d.add(const Duration(hours: 6)),
    );
  });

  test('去重按合并标记，排除吸奶取用和护理，保留同刻独立实记', () {
    final d = DateTime(2026, 1, 2, 23), at = d.toIso8601String();
    FeedEntry food(String id, String unit, [String merged = '']) => FeedEntry(
      occurred: at,
      amount: 20,
      unit: unit,
      note: '',
      feeder: '',
      id: id,
      recorded: at,
      author: '甲',
      mergedInto: merged,
    );
    MilkEntry side(String kind) => MilkEntry(
      occurred: at,
      kind: kind,
      lastSide: '左',
      leftSeconds: 30,
      rightSeconds: 60,
      leftMl: 30,
      rightMl: 30,
      batch: '',
      used: 10,
      id: kind,
      recorded: at,
      author: '乙',
      remaining: 0,
    );
    final rows = facts(
      [food('1', '毫升'), food('2', '克'), food('3', '毫升', '1'), food('4', '分钟')],
      [
        for (final k in ['亲喂', '取用', '吸奶']) side(k),
      ],
      [],
      [
        for (final k in ['混合', '洗澡'])
          {'time': d.millisecondsSinceEpoch, 'kind': k},
      ],
    );
    expect(rows.length, 5);
    expect(rows.where((r) => r.night).length, 3);
    expect(
      rows
          .where((r) => r.unit == '分钟')
          .map((r) => r.amount)
          .reduce((a, b) => a + b),
      21.5,
    );
    expect(rows.where((r) => r.kind == '尿布').length, 1);
  });
  test('已核实的跨午夜夜醒从两侧扣除，争议不扣', () {
    final d = DateTime(2026, 1, 2);
    final f = Fact(
      d.subtract(const Duration(hours: 1)),
      '睡眠',
      end: d.add(const Duration(hours: 1)),
      notes: [
        for (final disputed in [true, false])
          NightNote(
            occurred: d
                .subtract(Duration(minutes: disputed ? 30 : 10))
                .toIso8601String(),
            resumed: d.add(const Duration(minutes: 20)).toIso8601String(),
            disputed: disputed,
            author: '甲',
          ),
      ],
    );
    expect(f.minutes(DateTime(2026), d), 50);
    expect(f.minutes(d, DateTime(2026, 1, 3)), 40);
  });
}

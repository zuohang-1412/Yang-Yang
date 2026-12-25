import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/design.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/timeline.dart';

void main() {
  test('存档查询保留真实标题和约会标记，不读取完整长正文', () async {
    final dir = Directory.systemTemp.createTempSync();
    final messenger =
        TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
    const channel = MethodChannel('yangyang/epoch');
    messenger.setMockMethodCallHandler(channel, (call) async => dir.path);
    FlutterSecureStorage.setMockInitialValues({});
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      dir.deleteSync(recursive: true);
    });
    const owner = '虚构档案测试';
    for (final date in [false, true]) {
      await diaryRows(
        owner,
        append: {
          'author': owner,
          'subject': '自己',
          'kind': '日记',
          'time': '2026-12-24 15:30',
          'title': date ? '晚餐' : '一起去公园',
          'date': date,
          'body': '回忆' * 90,
        },
      );
    }
    final rows = await timelineRows(owner);
    expect(rows.map((e) => e['body'].length), [100, 100]);
    final list = localMoments(owner, rows, (_) => false);
    expect(list.singleWhere((e) => e.kind == '约会').title, '晚餐');
    expect(list.singleWhere((e) => e.kind == '日记').title, '一起去公园');
  });
  test('跨年按发生时间，同名不同家，删除、隐藏和换号不显示', () {
    Map<String, dynamic> row(String id, String family, String day) => {
      'author': 'a',
      'memberKey': 'member:$family:m',
      'subject': '禾',
      'body': id,
      'id': id,
      'kind': '时光日记',
      'occurredAt': day,
      'time': '2026-09-01',
    };
    final items = localMoments('a', [
      row('old', 'h1', '2024-12-31'),
      row('new', 'h2', '2025-01-01'),
      row('hidden', 'h1', '2024-12-31'),
      row('deleted', 'h1', '2024-12-31')..['trashedAt'] = 'x',
      row('other', 'h1', '2024-12-31')..['author'] = 'b',
    ], (id) => id == 'hidden').toList()..sort(compareMoments);
    expect(items.map((e) => e.title), ['new', 'old']);
    expect(items.map((e) => e.person).toSet(), hasLength(2));
  });

  test('同一篇影像只显示一次，标签不跨家，健康与日程保留来源日期', () {
    final base = {'author': 'a', 'subject': '自己', 'time': '2023-12-31'};
    final items = localMoments('a', [
      {
        ...base,
        'id': 'one',
        'kind': '时光日记',
        'journalFamily': 'h1',
        'journalPeople': {'member:h1:m': '小禾', 'member:h2:m': '另一个小禾'},
        'video': 'digest',
        'body': '虚构回忆',
      },
      {...base, 'id': 'two', 'kind': '健康', 'temperature': 36.5},
      {
        ...base,
        'id': 'three',
        'kind': '日程',
        'starts': '2024-01-01 09:00',
        'body': '虚构出发',
      },
      {...base, 'id': 'four', 'kind': '账目'},
    ], (_) => false).toList();
    expect(items.map((e) => e.kind), ['视频', '健康', '重要事件']);
    expect(items.first.tags, {'member:h1:m': '小禾'});
    expect(items[1].title, '体温 36.5 ℃');
    expect(items.last.day, '2024-01-01');
  });

  test('日记取标题，无标题时取正文首行，同日按本地时间倒序', () {
    final base = {
      'author': 'a',
      'kind': '日记',
      'time': '2026-12-24 12:05',
      'body': '第一行\n下一行',
    };
    final result = localMoments('a', [
      {...base, 'id': 'a', 'title': '  一起出发  '},
      {...base, 'id': 'b', 'time': '2026-12-24 14:30'},
      {...base, 'id': 'c', 'date': 1, 'time': '2026-12-24 09:30'},
    ], (_) => false).toList()..sort(compareMoments);
    expect(result.map((e) => e.title), ['第一行', '一起出发', '第一行']);
    expect(result.first.clock, '14:30');
    expect(result.last.kind, '约会');
  });

  const mine = Moment(
    'self',
    '自己',
    '2026-12-24',
    '日记',
    '冬天的早晨',
    tags: {'member:a:1': '小满'},
  );
  const other = Moment(
    'member:b:2',
    '小满',
    '2025-08-01',
    '成长礼',
    '第一次骑车',
    rights: '仅查看',
  );
  Widget view(List<Moment> items) => MaterialApp(
    theme: yangTheme(),
    home: ArchiveBrowser(
      items: items,
      status: '',
      onOpen: (_) {},
      onRefresh: () async {},
    ),
  );
  Future<void> hit(WidgetTester t, String text) async {
    final finder = find.text(text);
    await t.ensureVisible(finder);
    await t.pumpAndSettle();
    await t.tap(finder);
    await t.pumpAndSettle();
  }

  testWidgets('单年仅自己不显示无意义的筛选或权限，保留三个入口', (t) async {
    await t.pumpWidget(
      view(const [Moment('self', '自己', '2026-12-24', '健康', '体温 37.5 ℃')]),
    );
    await t.pumpAndSettle();
    for (final label in [
      '往事归档',
      '纪念日归档',
      '导出预览',
      '2026 年 12 月',
      '24',
      '周四',
      '体温 37.5 ℃',
    ]) {
      expect(find.text(label), findsOneWidget);
    }
    for (final label in ['全部人物', '全部年份', '本人记录', '自己']) {
      expect(find.text(label), findsNothing);
    }
  });
  testWidgets('年份与人物可组合，标签和同名家人独立，空结果可以重置', (t) async {
    await t.pumpWidget(view(const [mine, other]));
    await t.pumpAndSettle();
    await hit(t, '全部年份');
    await hit(t, '2026 年');
    expect(find.text('1 条匹配记录', findRichText: true), findsOneWidget);
    await hit(t, '全部人物');
    await hit(t, '小满 · 2');
    expect(find.text('冬天的早晨'), findsNothing);
    expect(find.text('第一次骑车'), findsNothing);
    await hit(t, '清除筛选');
    await hit(t, '全部人物');
    await hit(t, '小满 · 1');
    expect(find.text('冬天的早晨'), findsOneWidget);
    expect(find.text('第一次骑车'), findsNothing);
  });
  testWidgets('来源撤回后关闭共享摘要并撤掉人物选项', (t) async {
    await t.pumpWidget(view(const [other]));
    await t.pumpAndSettle();
    await hit(t, '第一次骑车');
    expect(find.text('档案详情'), findsOneWidget);
    expect(find.textContaining('分别授权'), findsOneWidget);
    await t.pumpWidget(view(const []));
    await t.pumpAndSettle();
    expect(find.text('档案详情'), findsNothing);
    expect(find.textContaining('小满'), findsNothing);
    expect(find.text('还没有可回看的记录'), findsOneWidget);
  });

  testWidgets('小屏大字可以搜索、清除无结果和关闭搜索', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 640);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    t.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await t.pumpWidget(view(const [mine, other]));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('搜索档案'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), '冬天');
    await t.pumpAndSettle();
    expect(find.text('第一次骑车'), findsNothing);
    expect(find.text('冬天的早晨'), findsOneWidget);
    await t.enterText(find.byType(TextField), '没有这个人');
    await t.pumpAndSettle();
    await hit(t, '清除筛选');
    expect(find.text('人生档案库'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('详情按需加载本人记录，保留只读，关闭后仍保留原筛选', (t) async {
    final ids = <String>[];
    await t.pumpWidget(
      MaterialApp(
        theme: yangTheme(),
        home: ArchiveBrowser(
          items: const [
            Moment('self', '自己', '2026-12-24', '日记', '去看雪', recordId: 'own'),
            other,
          ],
          status: '',
          onOpen: (_) {},
          onRefresh: () async {},
          onRead: (id) async {
            ids.add(id);
            return {'title': '去看雪', 'body': '白茫茫的一片'};
          },
        ),
      ),
    );
    await t.pumpAndSettle();
    await hit(t, '全部年份');
    await hit(t, '2026 年');
    expect(ids, isEmpty);
    await hit(t, '去看雪');
    expect(ids, ['own']);
    expect(find.text('白茫茫的一片'), findsOneWidget);
    expect(find.text('修改记录'), findsNothing);
    await t.pageBack();
    await t.pumpAndSettle();
    expect(find.text('2026 年'), findsOneWidget);
    expect(find.text('第一次骑车'), findsNothing);
  });
}

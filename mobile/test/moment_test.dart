import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/moment.dart';
import 'package:yangyang/features/todo.dart' show taskDay;
import 'package:yangyang/features/diary.dart' show recordDay, onDay;
import 'package:yangyang/features/offline_record.dart' show sharedText;

void main() {
  test('有期限的待办留在到期日，未定日期的待办完成后不跟着今天移动', () {
    final today = DateTime(2026, 12, 24);
    final yesterday = DateTime(2026, 12, 23, 11, 30);
    final tomorrow = DateTime(2026, 12, 25, 19);
    task({int due = 0, int mine = 0, int peer = 0}) => (
      id: 'one',
      title: '纸船',
      state: null,
      due: due,
      mine: mine,
      peer: peer,
      past: '',
      deletedMs: 0,
      trashDays: 0,
    );
    expect(taskDay(task(), today), today);
    expect(
      taskDay(task(mine: yesterday.millisecondsSinceEpoch), today),
      yesterday,
    );
    expect(
      taskDay(task(peer: yesterday.millisecondsSinceEpoch), today),
      yesterday,
    );
    expect(
      taskDay(
        task(
          due: tomorrow.millisecondsSinceEpoch,
          mine: yesterday.millisecondsSinceEpoch,
        ),
        today,
      ),
      tomorrow,
    );
  });

  testWidgets('筛选栏只显示生效条件，分类自动收起，中央新建菜单仍用于创建', (tester) async {
    var selected = MomentKind.all;
    var sharing = MomentSharing.all;
    final today = DateTime.now();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 345,
            child: StatefulBuilder(
              builder: (_, update) => MomentPicker(
                selected: selected,
                sharing: sharing,
                onSharing: (value) => update(() => sharing = value),
                day: today,
                onSelect: (k) => update(() => selected = k),
                onDay: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.text('购物清单'), findsNothing);
    expect(
      tester.getCenter(find.text('今天')).dy,
      tester.getCenter(find.text('全部分类')).dy,
    );
    await tester.tap(find.byTooltip('按分享范围'));
    await tester.pumpAndSettle();
    for (final item in MomentSharing.values) {
      expect(find.byKey(ValueKey('sharing-${item.name}')), findsOneWidget);
    }
    await tester.tap(find.text('我分享的'));
    await tester.pumpAndSettle();
    expect(sharing, MomentSharing.sent);
    await tester.tap(find.byTooltip('按分享范围'));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(sharing, MomentSharing.sent);
    for (final kind in [
      MomentKind.todo,
      MomentKind.anniversary,
      MomentKind.letter,
      MomentKind.all,
    ]) {
      await tester.tap(find.byTooltip('按分类'));
      await tester.pumpAndSettle();
      for (final option in MomentKind.values) {
        expect(find.byKey(ValueKey('moment-${option.name}')), findsOneWidget);
      }
      await tester.tap(find.byKey(ValueKey('moment-${kind.name}')));
      await tester.pumpAndSettle();
      expect(selected, kind);
      expect(find.text('我分享的'), findsOneWidget);
      expect(find.text('选择分类'), findsNothing);
      expect(find.text('今天'), findsOneWidget);
    }
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MomentGrid(
            options: MomentKind.values.skip(1).toList(),
            onSelect: (k) => selected = k,
          ),
        ),
      ),
    );
    expect(find.text('全部记录'), findsNothing);
    await tester.tap(find.text('纪念日'));
    expect(selected, MomentKind.anniversary);
    await tester.tap(find.text('照片或视频'));
    expect(selected, MomentKind.album);
    expect(tester.takeException(), isNull);
  });

  test('旧日记按实际内容归类，文字分享不代表收到原件', () {
    expect(MomentKind.of({}), MomentKind.diary);
    expect(MomentKind.of({'kind': '日记', 'date': true}), MomentKind.date);
    expect(MomentKind.of({'kind': '时光日记', 'body': '文字'}), MomentKind.diary);
    expect(MomentKind.of({'kind': '时光日记', 'video': 'v'}), MomentKind.album);
    expect(MomentKind.of({'kind': '影像', 'photo': 'p'}), MomentKind.album);
    expect(MomentKind.fromName('时光日记'), MomentKind.diary);
    for (final k in [
      MomentKind.health,
      MomentKind.shopping,
      MomentKind.money,
      MomentKind.schedule,
    ]) {
      expect(MomentKind.of({'kind': k.label}), k);
    }
  });

  test('分类与关键词取交集，隐藏的草稿、原件数据和标识不参与搜索', () {
    final row = {
      'kind': '购物清单',
      'shopping': {'风筝': true},
      'draft': '草稿内容',
      'id': 'ab-1234',
    };
    expect(matchesMoment(row, MomentKind.shopping, '风筝'), isTrue);
    expect(matchesMoment(row, MomentKind.health, '风筝'), isFalse);
    expect(matchesMoment(row, MomentKind.all, '草稿内容'), isFalse);
    expect(matchesMoment(row, MomentKind.all, 'ab-1234'), isFalse);
    expect(
      matchesMoment({'photo': 'base64'}, MomentKind.album, 'BASE64'),
      isFalse,
    );
    expect(
      matchesMoment({'kind': '账目', 'cents': 105}, MomentKind.money, '1.05'),
      isTrue,
    );
    expect(
      matchesMoment({'place': '湖边', 'date': true}, MomentKind.date, ' 湖边 '),
      isTrue,
    );
    expect(momentAmount(5), '¥0.05');
    expect(momentAmount(1800), '¥18.00');
  });

  test('日程和分享均以开始日排序，补记按发生日，回收站不显示', () {
    final row = <String, dynamic>{
      'kind': '日程',
      'time': '2025-12-31T18:30:00',
      'starts': '2026-01-01 12:00',
      'body': '野餐',
    };
    expect(recordDay(row), DateTime(2026, 1, 1, 12));
    expect(sharedMomentDay(sharedText(row)), recordDay(row));
    expect(sharedMomentDay('普通文字'), isNull);
    expect(sharedMomentDay('日记 · 无日期\n普通文字'), isNull);
    final old = {'occurredAt': '2025-11-25T08:00:00', 'time': row['time']};
    expect(
      onDay([
        row,
        old,
        {...old, 'trashedAt': 'now'},
      ], DateTime(2025, 11, 25)),
      [old],
    );
  });

  testWidgets('关闭不修改，日历选定日期直接生效，所有日期和取消可区分', (tester) async {
    DateTime? picked = DateTime(2026, 12, 24);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (_, update) => MomentPicker(
              selected: MomentKind.health,
              day: picked,
              onSelect: (_) => fail('不应改变分类'),
              onDay: (d) => update(() => picked = d),
            ),
          ),
        ),
      ),
    );
    Future<void> tap(Finder f) async {
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    await tap(find.byTooltip('按分类'));
    await tap(find.byTooltip('关闭'));
    await tap(find.byTooltip('按日期'));
    await tap(find.byTooltip('关闭'));
    expect(picked, DateTime(2026, 12, 24));
    await tap(find.byTooltip('按日期'));
    await tap(
      find.descendant(
        of: find.byType(CalendarDatePicker),
        matching: find.text('18'),
      ),
    );
    expect(picked, DateTime(2026, 12, 18));
    await tap(find.byTooltip('按日期'));
    await tap(find.byKey(const ValueKey('date-all')));
    expect(picked, isNull);
    expect(find.text('所有日期'), findsOneWidget);
    await tap(find.byTooltip('按日期'));
    await tap(find.byKey(const ValueKey('date-today')));
    expect(DateUtils.isSameDay(picked, DateTime.now()), isTrue);
    expect(find.text('健康'), findsOneWidget);
  });

  testWidgets('窄屏大字仍可切换分类，等温读数不会导致趋势线溢出', (tester) async {
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 600);
    tester.platformDispatcher.textScaleFactorTestValue = 1.8;
    MomentKind? selected;
    MomentSharing? sharing;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: Column(
              children: [
                MomentPicker(
                  selected: MomentKind.shopping,
                  onSharing: (value) => sharing = value,
                  day: DateTime(2020, 12, 31),
                  onSelect: (kind) => selected = kind,
                  onDay: (_) {},
                ),
                const TemperatureTrend([37, 37, 37]),
              ],
            ),
          ),
        ),
      ),
    );
    expect(find.text('最新 37.0 ℃'), findsOneWidget);
    await tester.tap(find.byTooltip('按分享范围'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('家人分享'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('家人分享'));
    await tester.pumpAndSettle();
    expect(sharing, MomentSharing.received);
    await tester.tap(find.byTooltip('按分类'));
    await tester.pumpAndSettle();
    final last = find.byKey(const ValueKey('moment-letter'));
    await tester.ensureVisible(last);
    await tester.pumpAndSettle();
    await tester.tap(last);
    await tester.pumpAndSettle();
    expect(selected, MomentKind.letter);
    await tester.tap(find.byTooltip('按日期'));
    await tester.pumpAndSettle();
    expect(find.byType(CalendarDatePicker), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

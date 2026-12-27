import 'dart:async';
import 'dart:convert';

import 'package:cupertino_ui/cupertino_ui.dart'
    show CupertinoDatePicker, CupertinoDatePickerMode;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/design.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/features/reminders.dart';
import 'package:yangyang/features/todo.dart';
import 'package:yangyang/features/task_week.dart' show RecordDateFilter;

class _Offline extends Fake implements IdentityRepository {
  @override
  Future<String?> diaryOwner() async => _owner;
}

const _owner = 'fixture';
final _now = DateTime(2028, 2, 28, 10);
final _ios = TargetPlatformVariant.only(TargetPlatform.iOS);

class _Notifications {
  final scheduled = <String, int>{};
  bool allow = false;
  bool lockScreen = true;
  bool summary = false;
  bool drop = false;
  int settingsOpened = 0;
  Completer<void>? writeGate;
  final delivered = <String, int>{};
  bool authorized = false;
  int shown = 0;
  int requests = 0;
  final writes = <Map>[];
  VoidCallback? onRequest;

  Future<Object?> handle(MethodCall call) async {
    switch (call.method) {
      case 'notificationSettings':
        return {
          'authorized': authorized,
          'lockScreen': lockScreen,
          'notificationCenter': true,
          'scheduledDelivery': summary,
        };
      case 'openNotificationSettings':
        settingsOpened++;
        return true;
      case 'todoReminders':
        return {...delivered, ...scheduled};
      case 'pendingTodoReminders':
        return scheduled;
      case 'authorized':
        return authorized;
      case 'show':
        shown++;
        return true;
      case 'request':
        requests++;
        onRequest?.call();
        return authorized = allow;
      case 'setTodo':
        final args = call.arguments as Map;
        writes.add(args);
        final key = args['id'] as String;
        final due = args['dueMs'] as int;
        if (due > 0) {
          await writeGate?.future;
          if (!drop) scheduled[key] = due;
        } else {
          scheduled.remove(key);
        }
        return true;
      case 'clearTodos':
        scheduled.clear();
        return null;
      default:
        throw MissingPluginException();
    }
  }
}

Future<TodosState> _start(
  WidgetTester t,
  _Notifications notices, {
  DateTime Function()? clock,
  bool timeline = false,
}) async {
  final dir = createLocalRecordFixture();
  final messenger = t.binding.defaultBinaryMessenger;
  const epoch = MethodChannel('yangyang/epoch');
  messenger.setMockMethodCallHandler(epoch, (_) async => dir.path);
  messenger.setMockMethodCallHandler(alerts, notices.handle);
  FlutterSecureStorage.setMockInitialValues({});
  addTearDown(() {
    messenger.setMockMethodCallHandler(epoch, null);
    messenger.setMockMethodCallHandler(alerts, null);
    dir.deleteSync(recursive: true);
  });
  final key = GlobalKey<TodosState>();
  await t.pumpWidget(
    MaterialApp(
      theme: yangTheme(),
      home: Scaffold(
        body: SingleChildScrollView(
          child: Todos(
            key: key,
            onDayChanged: timeline ? (_) {} : null,
            clock: clock ?? () => _now,
            owner: _owner,
            repo: _Offline(),
            verify: () async => true,
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  return key.currentState!;
}

Future<void> _tap(WidgetTester t, Finder target) async {
  await t.ensureVisible(target);
  await t.pumpAndSettle();
  await t.tap(target);
  await t.pumpAndSettle();
}

Future<void> _compose(WidgetTester t, TodosState state, String title) async {
  state.createTask();
  await t.pumpAndSettle();
  await t.enterText(find.byType(TextFormField), title);
  await t.pumpAndSettle();
}

void main() {
  testWidgets('编辑页一次保存待办与时间，原提醒随改期更新，清除日期后取消', (t) async {
    final notices = _Notifications()..authorized = true;
    final state = await _start(t, notices, timeline: true);
    await state.saveTask('取件', (
      due: DateTime(2028, 2, 28, 18).millisecondsSinceEpoch,
      remind: true,
    ));
    await t.pumpAndSettle();
    final id = (await todoRows(_owner)).single.id;
    final key = todoReminderKey(_owner, id);
    await _tap(t, find.text('取件'));
    await _tap(t, find.text('修改记录'));
    expect(find.text('编辑记录'), findsOneWidget);
    expect(find.byType(BottomSheet), findsNothing);
    expect(t.widget<SwitchListTile>(find.byType(SwitchListTile)).value, isTrue);
    await t.enterText(find.byType(TextFormField), '取快递');
    await _tap(t, find.text('18:00'));
    t
        .widget<CupertinoDatePicker>(find.byType(CupertinoDatePicker))
        .onDateTimeChanged(DateTime(2000, 1, 1, 12, 30));
    await _tap(t, find.text('确定'));
    await _tap(t, find.text('保存修改'));
    expect(find.text('待办详情'), findsOneWidget);
    expect(find.text('取快递'), findsOneWidget);
    final at = DateTime(2028, 2, 28, 12, 30).millisecondsSinceEpoch;
    expect(notices.scheduled, {key: at});
    expect((await todoRows(_owner)).single.due, at);
    await _tap(t, find.text('修改记录'));
    expect(find.text('12:30'), findsOneWidget);
    await _tap(t, find.byTooltip('清除日期'));
    await _tap(t, find.text('保存修改'));
    expect(notices.scheduled, isEmpty);
    final saved = (await todoRows(_owner)).single;
    expect(saved.id, id);
    expect(saved.due, 0);
    await _tap(t, find.text('修改记录'));
    expect(find.text('添加日期'), findsOneWidget);
    expect(find.text('到期时间'), findsNothing);
    await _tap(t, find.byTooltip('返回'));
    expect(find.text('待办详情'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  }, variant: _ios);

  testWidgets('保存期间保留待办弹层，系统确认后才能切走', (t) async {
    final gate = Completer<void>();
    final notices = _Notifications()
      ..authorized = true
      ..writeGate = gate;
    final state = await _start(t, notices);
    await _compose(t, state, '虚构等待');
    await _tap(t, find.text('到时提醒我'));
    await _tap(t, find.text('保存待办'));
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.byType(TextFormField), findsOneWidget);
    gate.complete();
    await t.pumpAndSettle();
    expect(find.byType(TextFormField), findsNothing);
    expect(find.textContaining('已安排提醒'), findsOneWidget);
    expect((await todoRows(_owner)).single.title, '虚构等待');
    await t.pumpWidget(const SizedBox());
  }, variant: _ios);

  testWidgets('编辑跨过到期时间时不能悄悄取消提醒并提交', (t) async {
    var now = _now;
    final state = await _start(
      t,
      _Notifications()..authorized = true,
      clock: () => now,
    );
    await _compose(t, state, '虚构超时');
    await _tap(t, find.text('到时提醒我'));
    now = DateTime(2028, 2, 28, 18);
    await _tap(t, find.text('保存待办'));
    expect(find.textContaining('请选择未来的时间'), findsOneWidget);
    expect(await todoRows(_owner), isEmpty);
    await _tap(t, find.text('到时提醒我'));
    await _tap(t, find.text('保存待办'));
    expect((await todoRows(_owner)).single.title, '虚构超时');
    await t.pumpWidget(const SizedBox());
  }, variant: _ios);

  testWidgets('待发列表缺失时不以系统写入返回值或已送达记录冒充成功', (t) async {
    final notices = _Notifications()
      ..authorized = true
      ..drop = true;
    final state = await _start(t, notices);
    await _compose(t, state, '虚构排程失败');
    await _tap(t, find.text('保存待办'));
    final task = (await todoRows(_owner)).single;
    notices.delivered[todoReminderKey(_owner, task.id)] = task.due;
    await _tap(t, find.text('虚构排程失败'));
    await _tap(t, find.text('设定到期时间'));
    await _tap(t, find.text('到时提醒我'));
    await _tap(t, find.text('保存到期时间'));
    expect(find.textContaining('未能设置本机提醒'), findsOneWidget);
    expect(state.hasReminder(task), isFalse);
    expect(find.text('设定到期时间'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  }, variant: _ios);

  testWidgets('锁屏关闭时保留待发提醒，提供通知设置入口，回前台复核', (t) async {
    final notices = _Notifications()
      ..authorized = true
      ..lockScreen = false;
    final state = await _start(t, notices);
    await _compose(t, state, '虚构锁屏');
    await _tap(t, find.text('到时提醒我'));
    await _tap(t, find.text('保存待办'));
    expect(find.textContaining('锁定屏幕'), findsOneWidget);
    expect(state.hasReminder((await todoRows(_owner)).single), isTrue);
    await _tap(t, find.text('去设置'));
    expect(notices.settingsOpened, 1);
    notices.lockScreen = true;
    notices.summary = true;
    state.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(find.textContaining('锁定屏幕'), findsNothing);
    expect(find.textContaining('定时摘要'), findsOneWidget);
    notices.summary = false;
    state.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(find.text('去设置'), findsNothing);
    await t.pumpWidget(const SizedBox());
  }, variant: _ios);

  testWidgets('授权期间已过期的待办保留，且不显示已安排提醒', (t) async {
    var now = _now;
    final notices = _Notifications()
      ..allow = true
      ..onRequest = () {
        now = DateTime(2028, 2, 28, 18);
      };
    final state = await _start(t, notices, clock: () => now);
    await _compose(t, state, '虚构授权耗时');
    await _tap(t, find.text('到时提醒我'));
    await _tap(t, find.text('保存待办'));
    expect(find.textContaining('提醒时间已过'), findsOneWidget);
    expect((await todoRows(_owner)).single.title, '虚构授权耗时');
    expect(find.textContaining('已安排提醒'), findsNothing);
    await t.pumpWidget(const SizedBox());
  }, variant: _ios);

  testWidgets('回前台时原定提醒不在待发列表，不再显示成功并保留待办', (t) async {
    final notices = _Notifications()..authorized = true;
    final state = await _start(t, notices);
    await _compose(t, state, '虚构队列变化');
    await _tap(t, find.text('到时提醒我'));
    await _tap(t, find.text('保存待办'));
    expect(find.textContaining('已安排提醒'), findsOneWidget);
    notices.scheduled.clear();
    state.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(find.textContaining('已安排提醒'), findsNothing);
    expect(find.textContaining('未找到待发提醒'), findsOneWidget);
    expect(find.text('虚构队列变化'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  }, variant: _ios);

  testWidgets('待办共用时光的日期和搜索，只显示符合条件的记录', (t) async {
    await _start(t, _Notifications());
    final tomorrow = _now.add(const Duration(days: 1));
    for (final (title, at) in [('取件', _now), ('纸船', tomorrow)]) {
      await todoRows(
        _owner,
        append: title,
        dueMs: at.millisecondsSinceEpoch,
        verify: () async => true,
      );
    }
    DateTime? selected = _now;
    var search = '';
    late StateSetter update;
    await t.pumpWidget(
      MaterialApp(
        theme: yangTheme(),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (ctx, change) {
              update = change;
              return SingleChildScrollView(
                child: Todos(
                  clock: () => _now,
                  repo: _Offline(),
                  owner: _owner,
                  verify: () async => true,
                  initialDay: selected,
                  query: search,
                  onDayChanged: (d) => change(() => selected = d),
                ),
              );
            },
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.byType(RecordDateFilter), findsNothing);
    expect(find.text('取件'), findsOneWidget);
    expect(find.text('纸船'), findsNothing);
    update(() => selected = null);
    await t.pumpAndSettle();
    expect(find.text('取件'), findsOneWidget);
    expect(find.text('纸船'), findsOneWidget);
    update(() => search = '纸');
    await t.pumpAndSettle();
    expect(find.text('取件'), findsNothing);
    update(() {
      selected = tomorrow;
      search = '';
    });
    await t.pumpAndSettle();
    expect(find.text('纸船'), findsOneWidget);
    expect(find.text('取件'), findsNothing);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('iOS 24 小时滚轮确认与取消，改期覆盖同一通知，完成取消通知', (t) async {
    final notices = _Notifications()..allow = true;
    final state = await _start(t, notices);
    await _compose(t, state, '虚构取件');
    expect(
      t.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
      isFalse,
    );
    await _tap(t, find.text('18:00'));
    final picker = t.widget<CupertinoDatePicker>(
      find.byType(CupertinoDatePicker),
    );
    expect(picker.mode, CupertinoDatePickerMode.time);
    expect(picker.use24hFormat, isTrue);
    picker.onDateTimeChanged(DateTime(2000, 1, 1, 12, 30));
    await _tap(t, find.text('取消'));
    expect(find.text('18:00'), findsOneWidget);
    await _tap(t, find.text('到时提醒我'));
    expect(notices.requests, 0);
    await _tap(t, find.text('保存待办'));
    final row = (await todoRows(_owner)).single;
    final key = todoReminderKey(_owner, row.id);
    expect(key, matches(RegExp(r'^[a-f0-9]{64}$')));
    expect(key, isNot(todoReminderKey('other', row.id)));
    expect(notices.requests, 1);
    expect(notices.scheduled, {
      key: DateTime(2028, 2, 28, 18).millisecondsSinceEpoch,
    });
    expect(notices.writes.single.keys, unorderedEquals(['id', 'dueMs']));
    await state.load();
    await t.pumpAndSettle();
    await _tap(t, find.text('虚构取件'));
    await _tap(t, find.text('已开启到时提醒 · 修改'));
    expect(t.widget<SwitchListTile>(find.byType(SwitchListTile)).value, isTrue);
    await _tap(t, find.text('18:00'));
    t
        .widget<CupertinoDatePicker>(find.byType(CupertinoDatePicker))
        .onDateTimeChanged(DateTime(2000, 1, 1, 12, 30));
    await _tap(t, find.text('确定'));
    expect(find.text('12:30'), findsOneWidget);
    await _tap(t, find.text('保存到期时间'));
    expect(notices.scheduled, {
      key: DateTime(2028, 2, 28, 12, 30).millisecondsSinceEpoch,
    });
    expect(notices.requests, 1);
    await _tap(t, find.byTooltip('完成 · 虚构取件'));
    expect(notices.scheduled, isEmpty);
    expect((await todoRows(_owner)).single.mine, _now.millisecondsSinceEpoch);
    await t.pumpWidget(const SizedBox());
  }, variant: _ios);

  testWidgets('无日期不请求通知，拒绝权限也不丢失待办', (t) async {
    final notices = _Notifications();
    final state = await _start(t, notices);
    await _compose(t, state, '虚构无日期');
    await _tap(t, find.text('到时提醒我'));
    await _tap(t, find.byTooltip('清除日期'));
    expect(find.text('到时提醒我'), findsNothing);
    await _tap(t, find.text('保存待办'));
    expect((await todoRows(_owner)).single.due, 0);
    expect(notices.requests, 0);
    expect(notices.writes, isEmpty);
    await _compose(t, state, '虚构拒绝');
    await _tap(t, find.text('到时提醒我'));
    await _tap(t, find.text('保存待办'));
    expect(notices.requests, 1);
    expect(notices.scheduled, isEmpty);
    expect(find.textContaining('请在系统设置中允许秧秧通知'), findsOneWidget);
    expect((await todoRows(_owner)).first.title, '虚构拒绝');
    await t.pumpWidget(const SizedBox());
  }, variant: _ios);

  testWidgets('删除须确认，只取消目标提醒，日常版不将待办放入回收站', (t) async {
    final notices = _Notifications()..allow = true;
    final state = await _start(t, notices);
    for (final title in ['虚构保留', '虚构删除']) {
      await _compose(t, state, title);
      await _tap(t, find.text('到时提醒我'));
      await _tap(t, find.text('保存待办'));
    }
    final rows = await todoRows(_owner);
    await _tap(t, find.text('虚构删除'));
    await _tap(t, find.byTooltip('删除待办 · 虚构删除'));
    await _tap(t, find.text('取消删除'));
    expect(notices.scheduled.length, 2);
    await _tap(t, find.byTooltip('删除待办 · 虚构删除'));
    if (serverRecordsEnabled) {
      expect(find.textContaining('回收站'), findsNothing);
      await _tap(t, find.text('永久删除'));
      expect(await todoRows(_owner, trash: true), isEmpty);
      expect(find.textContaining('待办回收站'), findsNothing);
    } else {
      await _tap(t, find.text('移入回收站'));
      expect((await todoRows(_owner, trash: true)).single.id, rows.first.id);
    }
    expect((await todoRows(_owner)).single.id, rows.last.id);
    expect(notices.scheduled.keys, [todoReminderKey(_owner, rows.last.id)]);
    await t.pumpWidget(const SizedBox());
  }, variant: _ios);

  testWidgets('小屏大字可以改时间，清除日期会移除已安排的提醒', (t) async {
    addTearDown(t.view.reset);
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 568);
    t.platformDispatcher.textScaleFactorTestValue = 1.7;
    final notices = _Notifications()..authorized = true;
    final state = await _start(t, notices);
    await _compose(t, state, '虚构小屏');
    await _tap(t, find.text('18:00'));
    await _tap(t, find.text('确定'));
    await _tap(t, find.text('到时提醒我'));
    await _tap(t, find.text('保存待办'));
    expect(notices.requests, 0);
    expect(notices.scheduled, hasLength(1));
    await _tap(t, find.text('虚构小屏'));
    await _tap(t, find.text('已开启到时提醒 · 修改'));
    await _tap(t, find.byTooltip('清除日期'));
    await _tap(t, find.text('清除到期时间'));
    expect((await todoRows(_owner)).single.due, 0);
    expect(notices.scheduled, isEmpty);
    await t.pumpWidget(const SizedBox());
  }, variant: _ios);

  testWidgets('家长的提醒和角标不包含孩子未分享的日记，家长到期待办仍会提醒', (t) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final notices = _Notifications()..authorized = true;
    await _start(t, notices);
    final rules = List.generate(3, (_) => ReminderRule());
    rules[1]
      ..enabled = true
      ..start = 0
      ..end = 0;
    await vault.write(
      key: 'reminders.v1.$_owner',
      value: jsonEncode({'rules': rules, 'seen': []}),
    );
    final now = DateTime.now().subtract(const Duration(minutes: 2));
    final rows = await diaryRows(
      '孩子',
      append: {
        'author': '孩子',
        'title': '豆苗日记',
        'body': '三颗星',
        'time': now.toIso8601String(),
        'kind': '日记',
        'subject': '自己',
      },
    );
    expect(rows.single['title'], '豆苗日记');
    await t.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(body: ReminderBell(_owner, _Offline())),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(t.widget<Badge>(find.byType(Badge)).isLabelVisible, isFalse);
    expect(notices.shown, 0);
    expect(notices.writes, isEmpty);
    await todoRows(
      _owner,
      append: '家长取件',
      dueMs: now.millisecondsSinceEpoch,
      verify: () async => true,
    );
    await t.pump(const Duration(minutes: 1));
    await t.pumpAndSettle();
    expect(t.widget<Badge>(find.byType(Badge)).isLabelVisible, isTrue);
    expect(notices.shown, 1);
  });

  testWidgets('已显示的本机提醒只保留铃铛角标，清掉通知后也不重复提醒', (t) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final notices = _Notifications()..authorized = true;
    await _start(t, notices);
    final due = DateTime.now()
        .subtract(const Duration(minutes: 2))
        .millisecondsSinceEpoch;
    final row = (await todoRows(
      _owner,
      append: '虚构到期',
      dueMs: due,
      verify: () async => true,
    )).single;
    final rules = List.generate(3, (_) => ReminderRule());
    rules[1]
      ..enabled = true
      ..start = 0
      ..end = 0;
    await vault.write(
      key: 'reminders.v1.$_owner',
      value: jsonEncode({'rules': rules, 'seen': []}),
    );
    notices.scheduled[todoReminderKey(_owner, row.id)] = due;
    await t.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(body: ReminderBell(_owner, _Offline())),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(t.widget<Badge>(find.byType(Badge)).isLabelVisible, isTrue);
    expect(notices.shown, 0);
    notices.scheduled.clear();
    await t.pump(const Duration(minutes: 1));
    await t.pumpAndSettle();
    expect(notices.shown, 0);
    await todoRows(
      _owner,
      append: '虚构另一件',
      dueMs: due,
      verify: () async => true,
    );
    await t.pump(const Duration(minutes: 1));
    await t.pumpAndSettle();
    expect(notices.shown, 1);
    await t.pumpWidget(const SizedBox());
  }, variant: _ios);

  testWidgets('过期事项不申请权限，切换账号使待处理的授权回调失效', (t) async {
    final notices = _Notifications()..allow = true;
    await _start(t, notices);
    await scheduleTodoReminder(
      _owner,
      'expired',
      _now.millisecondsSinceEpoch,
      verify: () async => true,
      clock: () => _now,
    );
    expect(notices.requests, 0);
    notices.scheduled['old'] = 1;
    notices.onRequest = () => IdentityRepository.sessionRevision.value++;
    await scheduleTodoReminder(
      _owner,
      'late',
      _now.add(const Duration(hours: 1)).millisecondsSinceEpoch,
      verify: () async => true,
      clock: () => _now,
    );
    await t.pumpAndSettle();
    expect(notices.scheduled, isEmpty);
    expect(notices.writes.where((e) => e['dueMs'] != 0), isEmpty);
    await t.pumpWidget(const SizedBox());
  }, variant: _ios);
}

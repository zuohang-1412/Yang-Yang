import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/features/personal_tools.dart';

class _Closure extends Transport {
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    expect(path, '/v1/me/closure/decision');
    return {'submitted': true, 'report': 'fixture'};
  }
}

class _Vault implements FlutterSecureStorage {
  final data = {
    IdentityRepository.sessionKey: 'fixture',
    IdentityRepository.bindingKey:
        '${sha256.convert(utf8.encode('fixture'))}:owner',
    'personal.record': 'keep',
  };
  Symbol? failure;
  String target = '.entry';
  Completer<void>? delay;
  final pending = Completer<void>();
  @override
  dynamic noSuchMethod(Invocation call) {
    final key = call.namedArguments[#key] as String;
    if (key.endsWith(target) && call.memberName == failure) {
      throw StateError('fixture');
    }
    if (call.memberName == #read) {
      final value = data[key];
      if (key.endsWith('.entry') && delay != null) {
        pending.complete();
        return delay!.future.then<String?>((_) => value);
      }
      return Future<String?>.value(value);
    }
    if (call.memberName == #delete) {
      data.remove(key);
    } else if (call.memberName == #write) {
      data[key] = call.namedArguments[#value] as String;
    } else {
      return super.noSuchMethod(call);
    }
    return Future<void>.value();
  }
}

void main() {
  late _Vault vault;
  late IdentityRepository repo;
  late int revision;
  setUp(() {
    vault = _Vault();
    final link = Transport();
    addTearDown(link.close);
    repo = IdentityRepository(ApiClient(link), vault);
    revision = IdentityRepository.sessionRevision.value;
  });
  test('只在主动启用后写入，拒绝无效、交叠与过期修改，切换保留', () async {
    Future<List<PeriodDates>> save(
      List<PeriodDates> before,
      List<PeriodDates> after,
    ) => repo.periods('owner', revision, expected: before, replacement: after);
    const first = ('2024-02-29', '2024-03-02');
    await expectLater(save([], [first]), throwsA(isA<ApiFailure>()));
    await repo.personalStage('owner', revision, select: PersonalStage.period);
    final rows = await save([], [first]);
    for (final invalid in [
      first,
      ('2024-03-02', ''),
      ('2023-02-29', ''),
      ('2020-02-02', '2020-02-01'),
      ('9999-01-01', ''),
      ('2024-1-1', ''),
    ]) {
      await expectLater(save(rows, [first, invalid]), throwsFormatException);
    }
    await expectLater(save([], []), throwsStateError);
    await repo.personalStage(
      'owner',
      revision,
      select: PersonalStage.preparing,
    );
    await expectLater(
      repo.periods('owner', revision),
      throwsA(isA<ApiFailure>()),
    );
    await repo.personalStage('owner', revision, select: PersonalStage.period);
    expect(await repo.periods('owner', revision), rows);
    expect(await save(rows, []), isEmpty);
    expect(vault.data.keys.any((k) => k.endsWith('.data')), isFalse);
  });
  test('时钟回拨可读、保留或删除原日期，不能改成新未来日', () async {
    await repo.personalStage('owner', revision, select: PersonalStage.period);
    await repo.periods(
      'owner',
      revision,
      expected: [],
      replacement: [('2024-01-01', '')],
    );
    final key = vault.data.keys.singleWhere((k) => k.endsWith('.data'));
    expect(key, isNot(contains('period')));
    vault.data[key] = '[["9999-01-01",""]]';
    final rows = await repo.periods('owner', revision);
    expect(rows.single, ('9999-01-01', ''));
    await expectLater(
      repo.periods(
        'owner',
        revision,
        expected: rows,
        replacement: [('9999-01-02', '')],
      ),
      throwsFormatException,
    );
    final both = await repo.periods(
      'owner',
      revision,
      expected: rows,
      replacement: [...rows, ('2020-02-02', '')],
    );
    expect(both.first, rows.single);
    expect(
      await repo.periods(
        'owner',
        revision,
        expected: both,
        replacement: [both.last],
      ),
      [both.last],
    );
  });
  test('损坏或读取失败不能按空列表覆盖，写删失败不成功', () async {
    await repo.personalStage('owner', revision, select: PersonalStage.period);
    final rows = await repo.periods(
      'owner',
      revision,
      expected: [],
      replacement: [('2024-01-01', '')],
    );
    final key = vault.data.keys.singleWhere((k) => k.endsWith('.data'));
    vault.target = '.data';
    for (final failure in [#read, #write, #delete]) {
      vault.failure = failure;
      await expectLater(
        repo.periods(
          'owner',
          revision,
          expected: rows,
          replacement: failure == #delete ? [] : [('2020-01-01', '')],
        ),
        throwsStateError,
      );
      expect(vault.data[key], '[["2024-01-01",""]]');
    }
    vault.failure = null;
    for (final raw in ['{', '[["2024-02-30",""]]', '[["2024-01-01"]]']) {
      vault.data[key] = raw;
      await expectLater(
        repo.periods('owner', revision, expected: [], replacement: rows),
        throwsA(anything),
      );
      expect(vault.data[key], raw);
    }
  });
  for (final action in ['换号', '切家', '失活']) {
    for (final editing in [true, false]) {
      testWidgets('$action 清除${editing ? "编辑草稿" : "删除确认"}', (t) async {
        await repo.personalStage(
          'owner',
          revision,
          select: PersonalStage.period,
        );
        await repo.periods(
          'owner',
          revision,
          expected: [],
          replacement: [('2024-01-01', '')],
        );
        await t.pumpWidget(
          MaterialApp(home: Scaffold(body: PersonalTools('owner', repo))),
        );
        Future<void> hit(String label) async {
          await t.ensureVisible(find.text(label));
          await t.tap(find.text(label));
          await t.pumpAndSettle();
        }

        await hit('小家 · 个人工具');
        await hit(editing ? '更正或补记结束' : '删除记录');
        if (editing) {
          await t.enterText(find.byType(TextField).first, '2024-01-02');
        } else {
          expect(find.text('确认删除'), findsOneWidget);
        }
        switch (action) {
          case '换号':
            IdentityRepository.sessionRevision.value++;
          case '切家':
            IdentityRepository.receiptScope.value++;
          default:
            t.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.inactive,
            );
            t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        }
        await t.pumpAndSettle();
        expect(find.textContaining('2024'), findsNothing);
        expect(find.byType(TextField), findsNothing);
        expect(find.text('确认删除'), findsNothing);
        expect(find.text('保存更正'), findsNothing);
        expect(vault.data.values, contains('[["2024-01-01",""]]'));
      });
    }
  }
  test('失活中断尚未提交的更正', () async {
    await repo.personalStage('owner', revision, select: PersonalStage.period);
    final rows = await repo.periods(
      'owner',
      revision,
      expected: [],
      replacement: [('2024-01-01', '')],
    );
    var active = true;
    vault.delay = Completer<void>();
    final saving = repo.periods(
      'owner',
      revision,
      expected: rows,
      replacement: [('2024-01-02', '')],
      active: () => active,
    );
    await vault.pending.future;
    active = false;
    vault.delay!.complete();
    vault.delay = null;
    await expectLater(saving, throwsA(isA<ApiFailure>()));
    expect(await repo.periods('owner', revision), rows);
  });
  testWidgets('保存和删除失败提示重读，不展示未经核实的结果', (t) async {
    await repo.personalStage('owner', revision, select: PersonalStage.period);
    vault.target = '.data';
    await t.pumpWidget(
      MaterialApp(home: Scaffold(body: PersonalTools('owner', repo))),
    );
    Future<void> hit(String label) async {
      await t.ensureVisible(find.text(label));
      await t.tap(find.text(label));
      await t.pumpAndSettle();
    }

    await hit('小家 · 个人工具');
    vault.failure = #write;
    await t.enterText(find.byType(TextField).first, '2024-01-01');
    await hit('保存记录');
    expect(find.textContaining('无法确认保存状态'), findsOneWidget);
    vault.failure = null;
    await hit('重新读取');
    expect(find.text('暂无记录'), findsOneWidget);
    await t.enterText(find.byType(TextField).first, '2024-01-01');
    await hit('保存记录');
    await hit('删除记录');
    vault.failure = #delete;
    await hit('确认删除');
    expect(find.textContaining('无法确认保存状态'), findsOneWidget);
    expect(find.text('暂无记录'), findsNothing);
    vault.failure = null;
    await hit('重新读取');
    expect(find.textContaining('2024-01-01'), findsOneWidget);
  });
  test('双计时独立，拒绝重复开始、时钟倒退与迟到覆盖', () async {
    const a = TimerKind.movement, b = TimerKind.contraction;
    const open = ('2023-12-31 23:59:59', '');
    const done = ('2023-12-31 23:59:59', '2024-01-01 00:00:01');
    expect(timerStamp(DateTime.parse('2023-12-31T10:59:59-05:00')), open.$1);
    expect(timerStamp(DateTime.parse('2024-01-01T00:00:01+08:00')), done.$2);
    Future<List<PeriodDates>> save(
      TimerKind kind,
      List<PeriodDates> before,
      List<PeriodDates> after,
    ) => repo.periods(
      'owner',
      revision,
      timer: kind,
      expected: before,
      replacement: after,
    );
    await expectLater(save(a, [], [open]), throwsA(isA<ApiFailure>()));
    await repo.personalStage('owner', revision, select: PersonalStage.pregnant);
    await save(a, [], [open]);
    await save(b, [], [open]);
    await expectLater(save(a, [], [open]), throwsStateError);
    await expectLater(save(a, [open], [open, open]), throwsFormatException);
    for (final bad in [
      '2023-12-31 23:59:58',
      open.$1,
      '2024-02-30 01:00:00',
      '9999-01-01 00:00:00',
    ]) {
      await expectLater(
        save(a, [open], [(open.$1, bad)]),
        throwsFormatException,
      );
    }
    await save(a, [open], [done]);
    expect(await repo.periods('owner', revision, timer: b), [open]);
    await save(a, [done], []);
    expect(await repo.periods('owner', revision, timer: b), [open]);
  });
  test('模拟回拨仍保留未结束原值，不能自动补时或覆盖损坏数据', () async {
    await repo.personalStage('owner', revision, select: PersonalStage.pregnant);
    Future<List<PeriodDates>> access([
      List<PeriodDates>? before,
      List<PeriodDates>? after,
    ]) => repo.periods(
      'owner',
      revision,
      timer: TimerKind.movement,
      expected: before,
      replacement: after,
    );
    await access([], [('2024-01-01 00:00:00', '')]);
    final key = vault.data.keys.singleWhere((k) => k.endsWith('.data'));
    expect(key, isNot(contains('movement')));
    const raw = '[["9999-01-01 00:00:00",""]]';
    vault.data[key] = raw;
    final before = await access();
    expect(before.single, ('9999-01-01 00:00:00', ''));
    await expectLater(
      access(before, [(before.single.$1, timerStamp(DateTime.now()))]),
      throwsFormatException,
    );
    expect(vault.data[key], raw);
    vault.data[key] = '{';
    await expectLater(access(before, []), throwsFormatException);
    expect(vault.data[key], '{');
  });
  testWidgets('连续点开始只写一条，异常离开锁屏后原值未结束', (t) async {
    await repo.personalStage('owner', revision, select: PersonalStage.pregnant);
    await t.pumpWidget(
      MaterialApp(home: Scaffold(body: PersonalTools('owner', repo))),
    );
    await t.tap(find.text('小家 · 个人工具'));
    await t.pumpAndSettle();
    final button = find.text('开始胎动计时');
    await t.ensureVisible(button);
    await t.tap(button);
    await t.tap(button);
    await t.pumpAndSettle();
    expect(find.textContaining('至 未结束'), findsOneWidget);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(find.textContaining('胎动'), findsNothing);
    expect(
      (await repo.periods(
        'owner',
        revision,
        timer: TimerKind.movement,
      )).single.$2,
      isEmpty,
    );
  });
  test('换号使迟到的计时读和排队写失效', () async {
    await repo.personalStage('owner', revision, select: PersonalStage.pregnant);
    vault.delay = Completer<void>();
    final read = repo.periods('owner', revision, timer: TimerKind.contraction);
    await vault.pending.future;
    final write = repo.periods(
      'owner',
      revision,
      timer: TimerKind.contraction,
      expected: [],
      replacement: [('2024-01-01 00:00:00', '')],
    );
    IdentityRepository.sessionRevision.value++;
    vault.delay!.complete();
    await Future.wait([
      for (final f in [read, write]) expectLater(f, throwsA(isA<ApiFailure>())),
    ]);
    expect(vault.data.keys.any((k) => k.endsWith('.data')), isFalse);
  });
  test('切家使迟到的计时读和排队写失效', () async {
    await repo.personalStage('owner', revision, select: PersonalStage.pregnant);
    vault.delay = Completer<void>();
    final read = repo.periods('owner', revision, timer: TimerKind.contraction);
    await vault.pending.future;
    final write = repo.periods(
      'owner',
      revision,
      timer: TimerKind.contraction,
      expected: [],
      replacement: [('2024-01-01 00:00:00', '')],
    );
    IdentityRepository.receiptScope.value++;
    vault.delay!.complete();
    await Future.wait([
      for (final f in [read, write]) expectLater(f, throwsA(isA<ApiFailure>())),
    ]);
    expect(vault.data.keys.any((k) => k.endsWith('.data')), isFalse);
  });
  test('切家使迟到的经期读和排队写失效', () async {
    await repo.personalStage('owner', revision, select: PersonalStage.period);
    vault.delay = Completer<void>();
    final read = repo.periods('owner', revision);
    await vault.pending.future;
    final write = repo.periods(
      'owner',
      revision,
      expected: [],
      replacement: [('2024-01-01', '')],
    );
    IdentityRepository.receiptScope.value++;
    vault.delay!.complete();
    await Future.wait([
      for (final f in [read, write]) expectLater(f, throwsA(isA<ApiFailure>())),
    ]);
    expect(vault.data.keys.any((k) => k.endsWith('.data')), isFalse);
  });
  test('暂停只删除本人入口，损坏值关闭，拒绝其他账号', () async {
    await repo.personalStage('owner', revision, select: PersonalStage.pregnant);
    final key = vault.data.keys.singleWhere((k) => k.endsWith('.entry'));
    await expectLater(
      repo.personalStage('other', revision),
      throwsA(isA<ApiFailure>()),
    );
    vault.data[key] = 'invalid';
    expect(await repo.personalStage('owner', revision), PersonalStage.off);
    await repo.personalStage('owner', revision, select: PersonalStage.off);
    expect(vault.data.containsKey(key), isFalse);
    expect(vault.data['personal.record'], 'keep');
  });
  test('换号使迟到读取和排队的开启失效', () async {
    vault.delay = Completer<void>();
    final read = repo.personalStage('owner', revision);
    await vault.pending.future;
    final write = repo.personalStage(
      'owner',
      revision,
      select: PersonalStage.preparing,
    );
    IdentityRepository.sessionRevision.value++;
    vault.delay!.complete();
    await Future.wait([
      for (final task in [read, write])
        expectLater(task, throwsA(isA<ApiFailure>())),
    ]);
    expect(vault.data.keys.any((k) => k.endsWith('.entry')), isFalse);
  });
  test('确认提交注销清除本人入口，保留其他账号', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final link = _Closure();
    addTearDown(link.close);
    final closing = IdentityRepository(ApiClient(link), vault);
    await closing.personalStage(
      'owner',
      revision,
      select: PersonalStage.pregnant,
    );
    for (final timer in TimerKind.values) {
      await closing.periods(
        'owner',
        revision,
        timer: timer,
        expected: [],
        replacement: [('2024-01-01 00:00:00', '')],
      );
    }
    await closing.personalStage(
      'owner',
      revision,
      select: PersonalStage.period,
    );
    await closing.periods(
      'owner',
      revision,
      expected: [],
      replacement: [('2024-01-01', '')],
    );
    vault.data['other.data'] = 'keep';
    vault.data['other.entry'] = 'preparing';
    await closing.decideClosure(
      const Decision(ticket: 'fixture', confirmed: true),
    );
    expect(vault.data.keys.where((k) => k.endsWith('.data')), ['other.data']);
    expect(vault.data.keys.where((k) => k.endsWith('.entry')), ['other.entry']);
  });
  test('延迟的保存不能覆盖随后提交的暂停', () async {
    vault.delay = Completer<void>();
    final saving = repo.personalStage(
      'owner',
      revision,
      select: PersonalStage.preparing,
    );
    await vault.pending.future;
    final pause = repo.personalStage(
      'owner',
      revision,
      select: PersonalStage.off,
    );
    vault.delay!.complete();
    vault.delay = null;
    await saving;
    expect(await pause, PersonalStage.off);
    expect(await repo.personalStage('owner', revision), PersonalStage.off);
  });
  testWidgets('读写失败不能假报开启或暂停，失活隐藏页面', (t) async {
    vault.failure = #read;
    await t.pumpWidget(
      MaterialApp(home: Scaffold(body: PersonalTools('owner', repo))),
    );
    Future<void> tap(String label) async {
      await t.tap(find.text(label));
      await t.pumpAndSettle();
    }

    await tap('小家 · 个人工具');
    vault.failure = #write;
    await tap('重新读取');
    await tap('选择备孕');
    vault.failure = null;
    await tap('重新读取');
    expect(find.text('入口已关闭'), findsOneWidget);
    await tap('选择孕期');
    vault.failure = #delete;
    await tap('暂停并关闭入口');
    expect(find.text('入口已关闭'), findsNothing);
    await tap('重新读取');
    expect(find.text('当前入口 · 孕期'), findsOneWidget);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(find.textContaining('孕期'), findsNothing);
  });
}

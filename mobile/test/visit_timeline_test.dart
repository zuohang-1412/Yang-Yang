import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/visit_timeline.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/diary_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  Future<bool> ok() async => true;
  final at = DateTime(2026, 1, 2);
  Visit draft({
    String kind = '体温',
    String source = '手记',
    String unit = '℉',
    String value = '98.60',
    String? previous,
    DateTime? time,
  }) => Visit(kind, time ?? at, value, unit, source, previous: previous);
  setUp(() {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('yangyang/epoch'),
          (call) async => dir.path,
        );
    FlutterSecureStorage.setMockInitialValues({});
  });
  test('原值与单位留痕，邻近实记须确认，旧版不能再次更正', () async {
    Future<List<Visit>> save(Visit v, {VisitConflict? approval}) =>
        localVisits('甲', 'self', ok, entry: v, approval: approval);
    final first = (await save(draft())).single;
    expect(first.author, '甲');
    expect(first.saved.isAfter(at), isTrue);
    await expectLater(
      save(draft(time: at.add(const Duration(minutes: 10)))),
      throwsA(isA<VisitConflict>()),
    );
    await save(draft(value: '99', previous: first.id));
    await expectLater(save(draft(previous: first.id)), throwsStateError);
    final next = draft();
    late VisitConflict approval;
    try {
      await save(next);
    } on VisitConflict catch (c) {
      approval = c;
    }
    await expectLater(
      save(draft(value: '97'), approval: approval),
      throwsA(isA<VisitConflict>()),
    );
    final all = await save(next, approval: approval);
    expect(all.length, 3);
    expect(all.last.value, '98.60');
    expect(all.last.unit, '℉');
  });
  test('按账号、家庭、授权隔离，末次核权失败回滚正文与附件', () async {
    const target = '家/人/授权';
    final report = Visit(
      '检查单',
      at,
      '虚构',
      '',
      '纸本',
      file: Uint8List.fromList([65]),
      text: true,
    );
    int n = 0;
    await expectLater(
      localVisits('甲', target, () async => ++n == 1, entry: report),
      throwsStateError,
    );
    expect(await localVisits('甲', target, ok), isEmpty);
    final row = (await localVisits('甲', target, ok, entry: report)).single;
    expect(row.file, isNull);
    expect(await visitFile('甲', target, row.id, ok), [65]);
    for (final (owner, key) in [
      ('乙', target),
      ('甲', 'self'),
      ('甲', '另家/人/授权'),
      ('甲', '家/人/新授权'),
    ]) {
      expect(await localVisits(owner, key, ok), isEmpty);
      await expectLater(visitFile(owner, key, row.id, ok), throwsStateError);
    }
    await expectLater(
      visitFile('甲', target, row.id, () async => false),
      throwsStateError,
    );
  });
  test('来源必填，测量必须有单位，未来只允许安排', () async {
    final later = DateTime.now().add(const Duration(days: 2));
    for (final e in [
      draft(source: ' '),
      draft(unit: ''),
      draft(value: 'NaN'),
      draft(time: later, kind: '实际就诊', unit: ''),
    ]) {
      await expectLater(
        localVisits('甲', 'self', ok, entry: e),
        throwsFormatException,
      );
    }
    expect(
      (await localVisits(
        '甲',
        'self',
        ok,
        entry: Visit('复诊安排', later, '门诊', '', '纸条'),
      )).single.kind,
      '复诊安排',
    );
  });

  test('逐一展示全部候选，新建或更正后须重新核对', () async {
    Future<List<Visit>> save(Visit v, [VisitConflict? approval]) =>
        localVisits('甲', 'self', ok, entry: v, approval: approval);
    Future<VisitConflict> check(Visit v, [VisitConflict? approval]) async {
      try {
        await save(v, approval);
      } on VisitConflict catch (c) {
        return c;
      }
      fail('必须核对');
    }

    final first = (await save(draft())).single;
    final second = draft(time: at.add(const Duration(minutes: 20)));
    await save(second, await check(second));
    final next = draft();
    final prompt = await check(next);
    expect(prompt.near.map((v) => v.id), [second.id, first.id]);
    final extra = draft(value: '99');
    await save(extra, await check(extra));
    final again = await check(next, prompt);
    expect(again.near.length, 3);
    final correction = draft(value: '99.5', previous: extra.id);
    await save(correction, await check(correction));
    final latest = await check(next, again);
    expect(latest.near.map((v) => v.id), contains(correction.id));
    expect(latest.near.map((v) => v.id), isNot(contains(extra.id)));
    expect((await save(next, latest)).length, 5);
  });

  testWidgets('选择文档迟到时已切人，重复确认时进入后台，再次失权不显示旧内容', (t) async {
    final repo = _Access();
    const one = (storyRef: 'one', target: '家/甲/授权', version: 1, label: '甲');
    const two = (storyRef: 'two', target: '家/乙/授权', version: 1, label: '乙');
    repo.children = [one, two];
    Future<void> open(LetterChild child) async {
      await t.pumpWidget(MaterialApp(home: VisitTimeline(repo, '甲', child)));
      await t.pumpAndSettle();
    }

    Future<void> hit(String label) async {
      final f = find.text(label);
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    final reply = Completer<Uint8List>();
    const channel = MethodChannel('yangyang/reminders');
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (_) => reply.future,
    );
    await open(one);
    await t.enterText(find.byType(TextField).at(1), '甲草稿');
    await hit('文档 TXT');
    await open(two);
    reply.complete(Uint8List.fromList([65]));
    await t.pumpAndSettle();
    expect(find.text('移除文档'), findsNothing);
    expect(find.text('甲草稿'), findsNothing);
    expect(find.textContaining('未能核验权限'), findsNothing);
    for (final value in ['乙原文', '乙补录']) {
      await t.enterText(find.byType(TextField).at(1), value);
      await t.enterText(find.byType(TextField).at(2), '虚构来源');
      await hit('保存记录');
    }
    expect(find.text('已核对，分别保留'), findsOneWidget);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await t.pumpAndSettle();
    expect(find.textContaining('乙原文'), findsNothing);
    repo.children = [one];
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(find.textContaining('未能核验权限'), findsOneWidget);
    expect(find.textContaining('乙补录'), findsNothing);
    expect(find.text('已核对，分别保留'), findsNothing);
    await t.pumpWidget(const SizedBox());
  });
  test('每种记录单独回查，保留机构医生、来源和黄疸原单位', () async {
    for (final k in visitKinds) {
      final e = Visit(
        k,
        at,
        visitUnits.containsKey(k) ? '12.30' : '虚构内容',
        visitUnits[k]?.last ?? '',
        '门诊单',
        clinic: '虚构机构',
        doctor: '虚构医生',
      );
      await localVisits('甲', 'self', ok, entry: e);
    }
    final all = await localVisits('甲', 'self', ok);
    expect(all.map((v) => v.kind), unorderedEquals(visitKinds));
    expect(
      all.every(
        (v) =>
            v.clinic == '虚构机构' &&
            v.doctor == '虚构医生' &&
            v.source == '门诊单' &&
            v.at == at,
      ),
      isTrue,
    );
    expect(all.singleWhere((v) => v.kind == '黄疸测量').unit, 'mg/L');
  });
}

class _Access implements IdentityRepository {
  List<LetterChild> children = [];
  @override
  Future<List<LetterChild>> letterChildren(String owner, int revision) async =>
      children;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

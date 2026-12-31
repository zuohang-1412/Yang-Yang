import 'package:yangyang/features/ledger.dart';
import 'package:yangyang/features/medication.dart';
import 'package:yangyang/features/bowel.dart';
import 'package:yangyang/features/sleep.dart';
import 'package:yangyang/features/feeding.dart';
import 'package:yangyang/features/child_home.dart';
import 'package:yangyang/features/birth_story.dart';
import 'package:yangyang/features/week_book.dart';
import 'package:yangyang/features/week_guide.dart' show guideAvailable;
import 'package:yangyang/features/health_log.dart';

import 'dart:typed_data';

import 'package:flutter/services.dart' show MethodChannel;
import 'package:yangyang/features/preparation_record.dart';
import 'package:share_plus/share_plus.dart';

import 'dart:io';

import 'package:yangyang/features/cycle_privacy.dart';
import 'package:yangyang/features/cycle_trends.dart';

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

class _Arrangements extends Transport {
  final calls = <String>[];
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (path == '/v1/calendar/read') {
      return {
        'items': [
          for (final ref in ['family-a', 'family-b'])
            CalendarHome(
              grants: [],
              selfRef: ref,
              name: '同名',
              people: [],
              revision: 1,
              books: '',
              events: [],
              slots: [],
              windows: [],
            ).toJson(),
        ],
      };
    }
    final home = body!['owner'] as String;
    calls.add("$home/${body['action']}");
    if (body['action'] != 'read') throw const ApiFailure('refresh');
    return {
      'cards': [
        for (final id in ['11111111', '22222222'])
          DepartureCard(
            token: id,
            incoming: false,
            peer: '同行人',
            start: 1900000000000,
            place: home,
            state: 'accepted',
          ).toJson(),
      ],
    };
  }
}

class _Closure extends Transport {
  int roster = 1;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (path == '/v1/families') {
      return {
        'items': [
          {
            'familyId': 'family',
            'name': '家',
            'members': [
              for (final id in ['owner', 'other'])
                {
                  'profile': {'yangyangId': id, 'nickname': '禾'},
                  'relation': 'partner',
                },
            ],
            'rosterVersion': roster,
            'children': [],
          },
        ],
      };
    }
    if (path == '/v1/bindings/age-mode') {
      expect(method, 'GET');
      expect(body, isNull);
      return {'owner': 'owner', 'mode': 'teen', 'independent': false};
    }
    expect(path, '/v1/me/closure/decision');
    return {'submitted': true, 'report': 'fixture'};
  }
}

class _Choices extends Transport {
  bool otherMedication = false;
  bool offline = false;
  bool reverse = false;
  int version = 1;
  String home = 'family-0001', grant = 'grant-a';
  bool revoked = false;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) throw const ApiFailure('network');
    if (path == '/v1/me') {
      expectSync(body, isNull);
      return {'yangyangId': 'owner', 'nickname': '小禾'};
    }
    if (path == '/v1/medication-history') {
      expectSync(body!.keys.toList(), ['target']);
      return {
        'items': otherMedication
            ? [
                {
                  'id': 'another',
                  'author': '另一位代管人',
                  'mine': false,
                  'name': '模拟乙',
                  'occurred': '2025-03-01T10:40:10',
                  'confirmed': '2025-03-01T10:40:11',
                  'withdrawn': '',
                },
              ]
            : [],
      };
    }
    expectSync(path, '/v1/managed-children');
    expectSync(method, 'GET');
    expectSync(body, isNull);
    return {
      'items': [
        if (!revoked)
          for (final n in reverse ? [2, 1] : [1, 2])
            {
              'storyRef': 'person-$n',
              'childName': '同名',
              'familyName': '小家',
              'familyId': home,
              'rosterVersion': version,
              'childNumber': reverse ? 3 - n : n,
              'childRef': 'child-000$n',
              'authorizationRef': '$grant-$n',
            },
      ],
    };
  }
}

class _Vault implements FlutterSecureStorage {
  final data = {
    IdentityRepository.sessionKey: 'fixture',
    IdentityRepository.bindingKey:
        '${sha256.convert(utf8.encode('fixture'))}:owner',
    'personal.record': 'keep',
  };
  void Function()? afterWrite;
  Symbol? failure;
  String target = '.entry';
  String delayKey = '.entry';
  Completer<void>? delay;
  final pending = Completer<void>();
  @override
  dynamic noSuchMethod(Invocation call) {
    if (call.memberName == #readAll) {
      if (failure == #readAll) throw StateError('fixture');
      return Future.value(Map.of(data));
    }
    final key = call.namedArguments[#key] as String;
    if (key.endsWith(target) && call.memberName == failure) {
      throw StateError('fixture');
    }
    if (call.memberName == #read) {
      final value = data[key];
      if (key.endsWith(delayKey) && delay != null) {
        pending.complete();
        return delay!.future.then<String?>((_) => value);
      }
      return Future<String?>.value(value);
    }
    if (call.memberName == #delete) {
      data.remove(key);
    } else if (call.memberName == #write) {
      data[key] = call.namedArguments[#value] as String;
      final hook = afterWrite;
      afterWrite = null;
      hook?.call();
    } else {
      return super.noSuchMethod(call);
    }
    return Future<void>.value();
  }
}

class _Feeds extends Transport {
  final orders = <Map<String, dynamic>>[];
  final writes = <String>[];
  bool lose = false;
  String conflict = "";
  Completer<Map<String, dynamic>>? pendingRead;
  List<Map<String, dynamic>> entries = [];
  int starts = 0;
  String? failure;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (failure != null) throw ApiFailure(failure!);
    if (path.endsWith('/milk-history')) return {'items': []};
    if (path.endsWith('/milk-record')) {
      orders.add(body!);
      if (lose) throw const ApiFailure('network');
      return {'items': []};
    }
    if (path.endsWith('/feed-history')) {
      if (pendingRead != null) {
        final r = pendingRead!;
        pendingRead = null;
        return r.future;
      }
      return {'items': entries, 'conflict': ''};
    }
    if (path.endsWith('/feed-record') || path.endsWith('/sleep-start')) {
      writes.add(body!['requestId'] as String);
      if (lose) throw const ApiFailure('network');
      if (path.endsWith('/feed-record')) {
        return {'items': entries, 'conflict': conflict};
      }
    }
    if (path.endsWith('/sleep-current')) {
      return {'items': [], 'history': [], 'conflict': false};
    }
    if (path.endsWith('/sleep-start')) {
      starts++;
      return {
        'items': [
          {'sleepId': 'id', 'occurred': body!['occurred'], 'author': '小禾'},
        ],
        'history': [],
        'conflict': false,
      };
    }
    return {'items': [], 'conflict': ''};
  }
}

void main() {
  test('共同目标按名单隔离，同计数旧凭据无效，注销清理两个范围', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final link = _Closure();
    addTearDown(link.close);
    final vault = _Vault();
    final repo = IdentityRepository(ApiClient(link), vault);
    Future<String> setup() async {
      final initial = (await repo.savingsProgress(
        'owner',
        'other',
        action: '设目标',
        cents: 100,
      ))!;
      return (await repo.savingsProgress(
        'owner',
        'other',
        action: '允许贡献',
        version: initial.version,
      ))!.version;
    }

    final old = await setup();
    link.roster++;
    expect(await repo.savingsProgress('owner', 'other'), isNull);
    final fresh = await setup();
    expect(fresh, isNot(old));
    Future<void> contribute(String stamp) async {
      await repo.savingsProgress(
        'owner',
        'other',
        action: '贡献',
        cents: 20,
        version: stamp,
      );
    }

    await expectLater(contribute(old), throwsStateError);
    await Future.wait([
      contribute(fresh),
      expectLater(contribute(fresh), throwsStateError),
    ]);
    expect((await repo.savingsProgress('owner', 'other'))!.total, 20);
    final keys = vault.data.keys.where((k) => k.contains('.savingPair.'));
    expect(keys, hasLength(2));
    await repo.decideClosure(
      const Decision(ticket: 'fixture', confirmed: true),
    );
    expect(keys, isEmpty);
  });

  test('报销写前中断和写后丢回执，重建后并发换操作号仍只认领一次', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final link = _Closure();
    addTearDown(link.close);
    final vault = _Vault();
    IdentityRepository restart() => IdentityRepository(ApiClient(link), vault);
    final repo = restart();
    for (final id in ['A', 'B']) {
      await repo.ledger(
        'owner',
        Posting(id, '家', '卡', '支出', 1000, 20260101, ['', '', '', ''], ''),
      );
      await repo.ledger(
        'owner',
        Posting('开$id', '家', '卡', '垫付', 0, 20260101, [
          id,
          'CNY',
          '1',
          '10',
          '甲:10',
          '行:10',
          '乙:10',
        ], id),
      );
    }
    for (final i in [1, 2]) {
      Posting claim(String op) => Posting(op, '家', '', '报销', 0, 20260102, [
        '票$i',
        'CNY',
        '3',
        '乙',
        '甲',
        'A:1,B:2',
      ], '');
      vault.afterWrite = () {
        if (i == 1) throw StateError('journal');
        vault.afterWrite = () => throw StateError('lost');
      };
      await expectLater(repo.ledger('owner', claim('操作$i')), throwsStateError);
      final cold = restart();
      await Future.wait([
        cold.ledger('owner', claim('重发$i')),
        repo.ledger('owner', claim('操作$i')),
      ]);
      final l = await cold.ledger('owner');
      for (final a in l.advances.values) {
        expect(a.history, hasLength(i));
        expect(a.due[('乙', '甲')], 1000 - i * (a.entry.to == 'A' ? 100 : 200));
      }
      expect(l.balance('家', '卡'), -2000);
    }
  });

  test('账户落盘前中断和落盘后丢回执均按原单恢复，注销清理本人', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final link = _Closure();
    addTearDown(link.close);
    final vault = _Vault();
    IdentityRepository restart() => IdentityRepository(ApiClient(link), vault);
    final repo = restart();
    Posting row(String id, String account, [String to = '']) => Posting(
      id,
      '家',
      account,
      to.isEmpty ? '收入' : '转账',
      100,
      20260101,
      ['', '', '', ''],
      to,
    );
    await repo.ledger('owner', row('1', '现金'));
    await repo.ledger('owner', row('2', '卡'));
    for (final id in ['3', '4']) {
      final transfer = row(id, '现金', '卡');
      vault.afterWrite = () {
        if (id == '3') {
          throw StateError('journal');
        }
        vault.afterWrite = () => throw StateError('lost');
      };
      await expectLater(repo.ledger('owner', transfer), throwsStateError);
      final next = restart();
      final recovered = await next.ledger('owner');
      expect(recovered.balance('家', '卡'), id == '3' ? 200 : 300);
      await Future.wait([
        next.ledger('owner', transfer),
        repo.ledger('owner', transfer),
      ]);
      expect(
        (await repo.ledger('owner')).balance('家', '现金'),
        id == '3' ? 0 : -100,
      );
    }
    final before = await repo.ledger('owner');
    final plan = await repo.ledger(
      'owner',
      before.order('series', '周期支出', '家', '卡', 20260131, 50, 2),
    );
    final confirm = plan.order(
      'actual',
      '实付',
      '家',
      '卡',
      20260201,
      60,
      0,
      'series/0',
    );
    vault.afterWrite = () {
      vault.afterWrite = () => throw StateError('lost');
    };
    await expectLater(repo.ledger('owner', confirm), throwsStateError);
    final cold = restart();
    expect((await cold.ledger('owner')).balance('家', '卡'), 240);
    await Future.wait([
      cold.ledger('owner', confirm),
      repo.ledger('owner', confirm),
    ]);
    expect((await cold.ledger('owner')).balance('家', '卡'), 240);
    final saving = (await cold.ledger('owner'))
        .order('saving', '储蓄', '家', '卡', 20260201, 101, 2, '旅行');
    vault.afterWrite = () {
      vault.afterWrite = () => throw StateError('lost');
    };
    await expectLater(repo.ledger('owner', saving), throwsStateError);
    final restored = restart();
    await Future.wait([
      restored.ledger('owner', saving),
      repo.ledger('owner', saving),
    ]);
    final recoveredPlan = await restored.ledger('owner');
    expect(recoveredPlan.saved(('家', '卡', 202602)), 51);
    expect(recoveredPlan.budget('家', '卡', 202602), (60, 50));
    expect(recoveredPlan.balance('家', '卡'), 240);
    await repo.hideAmounts('owner', true);
    expect(await repo.amountsHidden('owner'), true);
    await expectLater(repo.ledger('other'), throwsA(isA<ApiFailure>()));
    await repo.decideClosure(
      const Decision(ticket: 'fixture', confirmed: true),
    );
    expect(
      vault.data.keys.any(
        (k) => k.contains('.ledger.') || k.contains('.hideAmounts.'),
      ),
      isFalse,
    );
  });

  testWidgets('离线重开不显示旧计时，联网核权恢复跨夜提醒，撤权关闭', (t) async {
    final api = _Feeds()..failure = 'network';
    final vault = _Vault();
    final repo = IdentityRepository(ApiClient(api), vault);
    final rev = IdentityRepository.sessionRevision.value;
    final start = DateTime.now()
        .subtract(const Duration(hours: 1))
        .millisecondsSinceEpoch;
    final raw = jsonEncode({
      'kind': '亲喂',
      'start': start,
      'since': start,
      'side': '左',
      '左': 0,
      '右': 0,
      'remind': true,
      'id': 'private',
    });
    await repo.milkDraft('grant', rev, () => true, replace: raw);
    final restored = IdentityRepository(ApiClient(api), vault);
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => FeedingPage(restored, 'grant', '豆豆'),
              ),
            ),
            child: const Text('进入'),
          ),
        ),
      ),
    );
    await t.tap(find.text('进入'));
    await t.pumpAndSettle();
    expect(find.text('亲喂和吸奶计时'), findsNothing);
    expect(find.textContaining('侧计时中'), findsNothing);
    api.failure = null;
    await t.pump(const Duration(seconds: 6));
    await t.pumpAndSettle();
    await t.tap(find.text('亲喂和吸奶计时'));
    await t.pumpAndSettle();
    expect(find.text('已到提醒时间，可换边'), findsOneWidget);
    expect(api.orders, isEmpty);
    api.failure = 'care_inactive';
    await t.pump(const Duration(seconds: 6));
    await t.pumpAndSettle();
    expect(find.textContaining('侧计时中'), findsNothing);
    expect(find.text('进入'), findsOneWidget);
    expect(api.orders, isEmpty);
  });

  testWidgets('跨夜短换边逐侧取整，离线隐藏，原单重试分秒不变', (t) async {
    final api = _Feeds(), vault = _Vault();
    final repo = IdentityRepository(ApiClient(api), vault);
    final rev = IdentityRepository.sessionRevision.value;
    final start = DateTime(2026, 1, 1, 23, 59, 59);
    final raw = jsonEncode({
      'kind': '亲喂',
      'start': start.millisecondsSinceEpoch,
      'side': '右',
      '左': 1800,
      '右': 1400,
      'id': 'night',
    });
    await repo.milkDraft('a/b/c', rev, () => true, replace: raw);
    for (final key in ['x/b/c', 'a/x/c', 'a/b/x']) {
      expect(await repo.milkDraft(key, rev, () => true), isNull);
    }
    final binding = vault.data[IdentityRepository.bindingKey]!;
    vault.data[IdentityRepository.bindingKey] = binding.replaceAll(
      ':owner',
      ':another',
    );
    expect(await repo.milkDraft('a/b/c', rev, () => true), isNull);
    vault.data[IdentityRepository.bindingKey] = binding;
    await t.pumpWidget(MaterialApp(home: FeedingPage(repo, 'a/b/c', '豆豆')));
    Future<void> hit(String text) async {
      await t.pumpAndSettle();
      await t.ensureVisible(find.text(text));
      await t.tap(find.text(text));
      await t.pumpAndSettle();
    }

    await hit('亲喂和吸奶计时');
    expect(find.text('左侧 0分1秒'), findsOneWidget);
    expect(find.text('右侧 0分1秒'), findsOneWidget);
    api.lose = true;
    await hit('确认实记');
    expect(find.textContaining('待确认'), findsNothing);
    expect(api.orders.single['leftSeconds'], 1);
    expect(api.orders.single['rightSeconds'], 1);
    expect(DateTime.parse(api.orders.single['occurred']).toLocal(), start);
    api.lose = false;
    await hit('联网核对');
    expect(find.text('右侧 0分1秒'), findsOneWidget);
    await hit('原单重试');
    expect(api.orders.last, api.orders.first);
    expect(await repo.milkDraft('a/b/c', rev, () => true), isNull);
  });

  testWidgets('不足一秒换边不挪秒，重复结束只产生一份本机草稿', (t) async {
    final api = _Feeds(), repo = IdentityRepository(ApiClient(api), _Vault());
    final rev = IdentityRepository.sessionRevision.value;
    final now = DateTime.now().millisecondsSinceEpoch;
    await repo.milkDraft(
      'a',
      rev,
      () => true,
      replace: jsonEncode({
        'kind': '亲喂',
        'start': now - 2999,
        'since': now - 2200,
        'side': '右',
        '左': 799,
        '右': 0,
        'id': 'same',
        'remind': false,
      }),
    );
    await t.pumpWidget(MaterialApp(home: FeedingPage(repo, 'a', '豆豆')));
    await t.pumpAndSettle();
    await t.tap(find.text('亲喂和吸奶计时'));
    await t.pumpAndSettle();
    final end = find.text('结束计时');
    await t.ensureVisible(end);
    await t.tap(end);
    await t.tap(end);
    await t.pumpAndSettle();
    expect(find.textContaining('待确认'), findsOneWidget);
    expect(find.text('左侧 0分0秒'), findsOneWidget);
    expect(api.orders, isEmpty);
    final saved = jsonDecode((await repo.milkDraft('a', rev, () => true))!);
    expect(saved['id'], 'same');
    expect(saved['since'], isNull);
    await t.ensureVisible(find.text('确认实记'));
    await t.tap(find.text('确认实记'));
    await t.pumpAndSettle();
    expect(api.orders.single['leftSeconds'], 0);
    expect(api.orders.single['rightSeconds'], saved['右'] ~/ 1000);
  });

  testWidgets('断网保存后撤权不显示排便草稿，换号切家不沿用', (t) async {
    final api = _Feeds();
    final vault = _Vault();
    final repo = IdentityRepository(ApiClient(api), vault);
    final revision = IdentityRepository.sessionRevision.value;
    await t.pumpWidget(MaterialApp(home: BowelPage(repo, 'a', '豆豆')));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).last, '私密备注');
    api.failure = 'network';
    await t.tap(find.text('确认记录排便'));
    await t.pumpAndSettle();
    expect(find.textContaining('私密备注'), findsNothing);
    expect((await repo.bowelDraft('a', revision))!.note, '私密备注');
    expect(await repo.bowelDraft('b', revision), isNull);
    api.failure = 'care_unavailable';
    await t.tap(find.text('刷新核权'));
    await t.pumpAndSettle();
    expect(find.textContaining('私密备注'), findsNothing);
    expect(find.text('重试原记录'), findsNothing);
    IdentityRepository.receiptScope.value++;
    await t.pumpAndSettle();
    expect(find.text('豆豆'), findsNothing);
    vault.data[IdentityRepository.bindingKey] =
        '${sha256.convert(utf8.encode('fixture'))}:other';
    expect(await repo.bowelDraft('a', revision), isNull);
  });

  for (final kind in ['喂养', '辅食', '睡眠']) {
    final feed = kind != '睡眠';
    final trial = kind == '辅食';
    testWidgets('首次断网恢复草稿，丢回执只手动按原编号重试 · $kind', (t) async {
      final api = _Feeds()..failure = 'network';
      final repo = IdentityRepository(ApiClient(api), _Vault());
      final rev = IdentityRepository.sessionRevision.value;
      final time = DateTime.now().toUtc().toIso8601String();
      if (feed) {
        await repo.feedingDraft(
          'a',
          rev,
          save: FeedRequest(
            target: 'a',
            occurred: time,
            amount: 120,
            unit: '毫升',
            feeder: '',
            note: trial ? '〔辅食尝试 v1〕辅食 · 南瓜粥\n食材 · 大米\n观察 · 原备注' : '原备注',
            requestId: 'one',
            decision: 'check',
            candidate: '',
          ),
        );
      } else {
        await repo.sleepDraft(
          'a',
          rev,
          save: SleepDraft(
            SleepRequest(target: 'a', occurred: time, requestId: 'one'),
            null,
          ),
        );
      }
      await t.pumpWidget(
        MaterialApp(
          home: feed
              ? FeedingPage(repo, 'a', '豆豆')
              : SleepPage(repo, 'a', '豆豆'),
        ),
      );
      await t.pumpAndSettle();
      expect(find.textContaining('可能过期'), findsOneWidget);
      api.failure = null;
      await t.pump(const Duration(seconds: 6));
      await t.pumpAndSettle();
      if (trial) {
        expect(find.text('南瓜粥'), findsOneWidget);
        await t.scrollUntilVisible(
          find.text('一句观察'),
          150,
          scrollable: find.byType(Scrollable).first,
        );
        await t.pumpAndSettle();
      }
      if (feed && !trial) {
        await t.scrollUntilVisible(
          find.text('确认保存本次喂养'),
          150,
          scrollable: find.byType(Scrollable).first,
        );
        await t.pumpAndSettle();
      }
      expect(find.textContaining(feed ? '原备注' : '待核验草稿'), findsOneWidget);
      expect(api.writes, isEmpty);
      for (final lose in [true, false]) {
        api.lose = lose;
        final button = find.text(feed ? '确认保存本次喂养' : '按原时间重试');
        if (feed) {
          await t.scrollUntilVisible(
            button,
            150,
            scrollable: find.byType(Scrollable).first,
          );
        }
        await Scrollable.ensureVisible(t.element(button), alignment: 0.5);
        await t.pumpAndSettle();
        await t.tap(button);
        await t.pumpAndSettle();
        await t.pump(const Duration(seconds: 6));
        await t.pumpAndSettle();
        expect(api.writes, lose ? ['one'] : ['one', 'one']);
      }
    });
  }
  testWidgets('迟到轮询不能清除新冲突，候选消失后可重新核对', (t) async {
    final api = _Feeds();
    final repo = IdentityRepository(ApiClient(api), _Vault());
    await t.pumpWidget(MaterialApp(home: FeedingPage(repo, 'a', '豆豆')));
    await t.pumpAndSettle();
    await t.binding.setSurfaceSize(const Size(480, 1300));
    addTearDown(() => t.binding.setSurfaceSize(null));
    final pending = Completer<Map<String, dynamic>>();
    api.pendingRead = pending;
    await t.pump(const Duration(seconds: 6));
    final time = DateTime.now().toUtc().toIso8601String();
    api.entries = [
      {
        'id': 'match',
        'author': '同名',
        'recorded': time,
        'occurred': time,
        'mergedInto': '',
        'unit': '毫升',
        'amount': 120.0,
        'note': '',
        'feeder': '',
      },
    ];
    api.conflict = 'match';
    await t.enterText(find.byType(TextField).first, '120');
    final save = find.text('确认保存本次喂养');
    await t.ensureVisible(save);
    await t.tap(save);
    await t.pumpAndSettle();
    expect(api.writes, hasLength(1));
    expect(find.textContaining('可能是同一次喂养'), findsOneWidget);
    pending.complete({'items': [], 'conflict': ''});
    await t.pumpAndSettle();
    expect(find.text('分别保留'), findsOneWidget);
    api.entries = [];
    await t.pump(const Duration(seconds: 6));
    await t.pumpAndSettle();
    expect(save, findsOneWidget);
    expect(find.textContaining('原合并记录已变化'), findsOneWidget);
    expect(api.writes, hasLength(1));
  });
  testWidgets('同名不同实记分别通知，同一条断网恢复不重报，后台隐藏', (t) async {
    final api = _Feeds();
    final repo = IdentityRepository(ApiClient(api), _Vault());
    final time = DateTime.now().toUtc().toIso8601String();
    Map<String, dynamic> row(String id) => {
      'id': id,
      'author': '同名',
      'recorded': time,
      'occurred': time,
      'mergedInto': '',
      'unit': '毫升',
      'amount': 120.0,
      'note': '',
      'feeder': '',
    };
    api.entries = [row('a')];
    await t.pumpWidget(MaterialApp(home: FeedingPage(repo, 'a', '豆豆')));
    await t.pumpAndSettle();
    final alert = find.textContaining('有新实记');
    expect(alert, findsNothing);
    api.entries = [row('b'), row('a')];
    await t.pump(const Duration(seconds: 6));
    await t.pumpAndSettle();
    expect(alert, findsOneWidget);
    api.failure = 'network';
    await t.pump(const Duration(seconds: 6));
    await t.pumpAndSettle();
    api.failure = null;
    await t.pump(const Duration(seconds: 6));
    await t.pumpAndSettle();
    expect(alert, findsNothing);
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      t.binding.handleAppLifecycleStateChanged(state);
    }
    await t.pumpAndSettle();
    expect(find.text('豆豆'), findsNothing);
  });
  testWidgets('原授权的夜醒草稿不能随同名换人或撤回重授迁移', (t) async {
    final vault = _Vault();
    final repo = IdentityRepository(ApiClient(_Feeds()), vault);
    final revision = IdentityRepository.sessionRevision.value;
    const pending = SleepDraft(
      SleepRequest(
        target: 'a',
        occurred: '2026-01-01T00:00:00Z',
        requestId: 'one',
      ),
      'sleep',
      '2026-01-01T00:01:00Z',
    );
    await repo.sleepDraft('a', revision, save: pending);
    for (final other in ['b', 'renewed']) {
      expect(await repo.sleepDraft(other, revision), isNull);
      await expectLater(
        repo.sleepDraft(other, revision, save: pending),
        throwsA(isA<ApiFailure>()),
      );
    }
    await t.pumpWidget(MaterialApp(home: SleepPage(repo, 'a', '豆豆')));
    await t.pumpAndSettle();
    expect(find.textContaining('待核验草稿'), findsOneWidget);
    await t.pumpWidget(MaterialApp(home: SleepPage(repo, 'b', '豆豆')));
    await t.pumpAndSettle();
    expect(find.text('按原时间重试'), findsNothing);
    expect((await repo.sleepDraft('a', revision))!.requestId, 'one');
    final key = vault.data.keys.singleWhere((k) => k.endsWith('.data'));
    final data = jsonDecode(vault.data[key]!);
    data['a']['target'] = 'b';
    vault.data[key] = jsonEncode(data);
    await expectLater(
      repo.sleepDraft('a', revision),
      throwsA(isA<ApiFailure>()),
    );
  });

  testWidgets('醒来草稿只绑定原睡眠，断网和撤权后不泄露', (t) async {
    final api = _Feeds();
    final repo = IdentityRepository(ApiClient(api), _Vault());
    final revision = IdentityRepository.sessionRevision.value;
    await t.pumpWidget(MaterialApp(home: SleepPage(repo, 'a', '豆豆')));
    await t.pumpAndSettle();
    await t.tap(find.text('确认现在入睡'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), '2021-02-30 01:02:03');
    await t.tap(find.text('记录醒来'));
    await t.pumpAndSettle();
    expect(find.textContaining('请核对醒来'), findsOneWidget);
    expect(await repo.sleepDraft('a', revision), isNull);
    await t.enterText(find.byType(TextField), '');
    api.failure = 'network';
    await t.tap(find.text('记录醒来'));
    await t.pumpAndSettle();
    final draft = await repo.sleepDraft('a', revision);
    expect(draft!.sleepId, 'id');
    expect(await repo.sleepDraft('b', revision), isNull);
    api.failure = 'care_inactive';
    await t.tap(find.text('重新核权'));
    await t.pumpAndSettle();
    expect(find.textContaining('待核验草稿'), findsNothing);
    expect(find.textContaining('小禾'), findsNothing);
    expect((await repo.sleepDraft('a', revision))!.requestId, draft.requestId);
  });

  testWidgets('无法核权时隐藏原时间，不误删同名孩子的草稿', (t) async {
    final api = _Feeds();
    final repo = IdentityRepository(ApiClient(api), _Vault());
    final revision = IdentityRepository.sessionRevision.value;
    await t.pumpWidget(MaterialApp(home: SleepPage(repo, 'a', '豆豆')));
    await t.pumpAndSettle();
    api.failure = 'care_unavailable';
    await t.tap(find.text('确认现在入睡'));
    await t.pumpAndSettle();
    expect(find.textContaining('待核验草稿'), findsNothing);
    final saved = await repo.sleepDraft('a', revision);
    expect(saved, isNotNull);
    expect(await repo.sleepDraft('b', revision), isNull);
    api.failure = null;
    await t.tap(find.text('重新核权'));
    await t.pumpAndSettle();
    expect(find.textContaining('待核验草稿'), findsOneWidget);
    expect(api.starts, 0);
    await t.tap(find.text('放弃本机草稿'));
    await t.pumpAndSettle();
    expect(await repo.sleepDraft('a', revision), isNull);
  });

  for (final signal in [
    IdentityRepository.sessionRevision,
    IdentityRepository.receiptScope,
  ]) {
    testWidgets(
      '入睡连点、旧回调和${signal == IdentityRepository.receiptScope ? '切家' : '换号'}隔离',
      (t) async {
        final api = _Feeds();
        final repo = IdentityRepository(ApiClient(api), _Vault());
        await t.pumpWidget(MaterialApp(home: SleepPage(repo, 'a', '豆豆')));
        await t.pumpAndSettle();
        final start = t
            .widget<FilledButton>(find.widgetWithText(FilledButton, '确认现在入睡'))
            .onPressed!;
        start();
        start();
        await t.pumpAndSettle();
        start();
        await t.pumpAndSettle();
        expect(api.starts, 1);
        expect(find.text('记录人 · 小禾'), findsOneWidget);
        signal.value++;
        await t.pumpAndSettle();
        expect(find.text('记录人 · 小禾'), findsNothing);
      },
    );
  }

  testWidgets('亲喂只收整分钟，切换单位不沿用数值', (t) async {
    final repo = IdentityRepository(ApiClient(_Feeds()), _Vault());
    await t.pumpWidget(MaterialApp(home: FeedingPage(repo, 'a', '豆豆')));
    await t.pumpAndSettle();
    final field = find.byType(TextField).first;
    Future<void> press(String label) async {
      await t.ensureVisible(find.text(label));
      await t.tap(find.text(label));
      await t.pumpAndSettle();
    }

    await press('亲喂（分钟）');
    for (final bad in ['', '0', '-1', 'NaN', '1.25', '1441']) {
      await t.enterText(field, bad);
      await press('确认保存本次喂养');
      expect(find.textContaining('请输入 1 至 1440'), findsOneWidget);
    }
    await t.enterText(field, '15');
    await press('毫升');
    expect(t.widget<TextField>(field).controller!.text, isEmpty);
    await t.enterText(field, '12.5');
    await press('克');
    expect(t.widget<TextField>(field).controller!.text, isEmpty);
    await press('亲喂（分钟）');
    await t.enterText(field, '1440');
    await press('暂存喂养草稿');
    final draft = await repo.feedingDraft(
      'a',
      IdentityRepository.sessionRevision.value,
    );
    expect(draft!.unit, '分钟');
    expect(draft.amount, 1440);
  });

  testWidgets('喂养草稿先核权，故障保留，撤权清屏', (t) async {
    final vault = _Vault();
    final link = _Feeds();
    final repo = IdentityRepository(ApiClient(link), vault);
    final revision = IdentityRepository.sessionRevision.value;
    final draft = FeedRequest(
      occurred: DateTime.now().toUtc().toIso8601String(),
      amount: 120,
      unit: '毫升',
      note: '豆豆专属',
      feeder: '姥姥',
      target: 'a',
      requestId: 'one',
      candidate: '',
      decision: 'check',
    );
    await repo.feedingDraft('a', revision, save: draft);
    await expectLater(
      repo.feedingDraft('a', revision, save: draft),
      throwsA(isA<ApiFailure>()),
    );
    expect(await repo.feedingDraft('b', revision), isNull);
    void login(String token, String owner) {
      vault.data[IdentityRepository.sessionKey] = token;
      vault.data[IdentityRepository.bindingKey] =
          '${sha256.convert(utf8.encode(token))}:$owner';
    }

    login('other', 'peer');
    expect(await repo.feedingDraft('a', revision), isNull);
    login('fresh', 'owner');
    expect((await repo.feedingDraft('a', revision))!.note, '豆豆专属');
    await repo.feedingDraft('a', revision, remove: 'older');
    link.failure = 'service_error';
    await t.pumpWidget(MaterialApp(home: FeedingPage(repo, 'a', '豆豆')));
    await t.pumpAndSettle();
    expect(find.text('豆豆专属'), findsNothing);
    expect(await repo.feedingDraft('a', revision), isNotNull);
    link.failure = null;
    await t.tap(find.text('重新核权'));
    await t.pumpAndSettle();
    await t.scrollUntilVisible(
      find.text('确认保存本次喂养'),
      150,
      scrollable: find.byType(Scrollable).first,
    );
    await t.pumpAndSettle();
    expect(find.text('豆豆专属'), findsOneWidget);
    link.failure = 'network';
    await t.scrollUntilVisible(
      find.text('确认保存本次喂养'),
      150,
      scrollable: find.byType(Scrollable).first,
    );
    await t.tap(find.text('确认保存本次喂养'));
    await t.pumpAndSettle();
    expect((await repo.feedingDraft('a', revision))!.requestId, 'one');
    link.failure = 'care_unavailable';
    await t.scrollUntilVisible(
      find.text('确认保存本次喂养'),
      150,
      scrollable: find.byType(Scrollable).first,
    );
    await t.tap(find.text('确认保存本次喂养'));
    await t.pumpAndSettle();
    expect(find.text('豆豆专属'), findsNothing);
    expect(find.text('姥姥'), findsNothing);
    expect(await repo.feedingDraft('a', revision), isNull);
  });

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

  test('同一快照并发确认只允许首笔，过期重试不覆盖', () async {
    final a = repo.writeCardAlerts('owner', revision, 'a', expected: null);
    final b = repo.writeCardAlerts('owner', revision, 'b', expected: null);
    await Future.wait([a, expectLater(b, throwsStateError)]);
    await expectLater(
      repo.writeCardAlerts('owner', revision, 'a', expected: null),
      throwsStateError,
    );
    expect(await repo.readCardAlerts('owner', revision), 'a');
  });
  test('个人阶段切换保留本机卡包规则', () async {
    await repo.writeCardAlerts('owner', revision, '虚构规则', expected: null);
    for (final stage in [
      PersonalStage.pregnant,
      PersonalStage.period,
      PersonalStage.off,
    ]) {
      await repo.personalStage('owner', revision, select: stage);
      expect(await repo.readCardAlerts('owner', revision), '虚构规则');
    }
  });

  for (final failure in [#read, #delete]) {
    test('注销时留言清理失败仍删除旧账号资料 $failure', () async {
      FlutterSecureStorage.setMockInitialValues({});
      final api = _Closure();
      addTearDown(api.close);
      final closing = IdentityRepository(ApiClient(api), vault);
      await closing.privateDay('owner', '2026-12-25', field: '心情', value: '轻松');
      final key = await closing.noteQueueKey('home');
      await closing.queueNote(
        key,
        const NoteEdit(
          family: 'home',
          member: 'me',
          relation: 'pair',
          action: 'send',
          ref: 'draft',
          kind: 'text',
          value: '虚构留言',
        ),
      );
      final local =
          "${IdentityRepository.sessionKey.replaceFirst(RegExp(r'\.session$'), '')}.profile.${sha256.convert(utf8.encode('owner'))}";
      for (final slot in ['letters', 'health-calendar']) {
        vault.data['${sha256.convert(utf8.encode('$local.$slot'))}.data'] =
            '虚构资料';
      }
      await closing.writeCardAlerts('owner', revision, '虚构资料', expected: null);
      vault.data[IdentityRepository.cardAlertKey('other')] = '他人规则';
      vault.target = failure == #read ? '.noteIndex' : key;
      vault.failure = failure;
      await expectLater(
        closing.decideClosure(
          const Decision(ticket: 'fixture', confirmed: true),
        ),
        throwsStateError,
      );
      expect(vault.data.containsKey(IdentityRepository.sessionKey), isFalse);
      expect(vault.data.containsKey(IdentityRepository.bindingKey), isFalse);
      expect(vault.data.values, isNot(contains('虚构资料')));
      expect(vault.data[IdentityRepository.cardAlertKey('other')], '他人规则');
      expect(vault.data.keys.where((s) => s.endsWith('.2026-12-25')), isEmpty);
      expect(vault.data['personal.record'], 'keep');
    });
  }

  for (final failure in [#readAll, #delete]) {
    test('注销后手记清理故障仍清除会话并报告错误 $failure', () async {
      FlutterSecureStorage.setMockInitialValues({});
      final api = _Closure();
      addTearDown(api.close);
      final closing = IdentityRepository(ApiClient(api), vault);
      await closing.privateDay('owner', '2026-12-25', field: '心情', value: '轻松');
      vault.target = '.2026-12-25';
      vault.failure = failure;
      await expectLater(
        closing.decideClosure(
          const Decision(ticket: 'fixture', confirmed: true),
        ),
        throwsStateError,
      );
      expect(vault.data.containsKey(IdentityRepository.sessionKey), isFalse);
      expect(vault.data.containsKey(IdentityRepository.bindingKey), isFalse);
      expect(vault.data['personal.record'], 'keep');
    });
  }

  testWidgets('同步刷新保留输入并在确认前核对另一作者相近记录', (t) async {
    final link = _Choices();
    addTearDown(link.close);
    repo = IdentityRepository(ApiClient(link), vault);
    final child = (await repo.letterChildren('owner', revision)).first;
    await t.pumpWidget(
      MaterialApp(home: MedicationPage(repo, child.target, child.label)),
    );
    await t.pumpAndSettle();
    final before = Map.of(vault.data);

    link.otherMedication = true;
    await t.ensureVisible(find.text('核对本家同步记录'));
    await t.tap(find.text('核对本家同步记录'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).first, '本机甲');
    await t.enterText(find.byType(TextField).last, '2025-03-01 10:10:10');
    await t.pump(const Duration(seconds: 6));
    await t.pumpAndSettle();
    expect(find.text('本机甲'), findsOneWidget);
    await t.ensureVisible(find.text('核对用药'));
    await t.tap(find.text('核对用药'));
    await t.pumpAndSettle();
    expect(find.textContaining('另一位代管人'), findsOneWidget);
    expect(find.text('已核对，另记一次'), findsOneWidget);
    link.otherMedication = false;
    await t.tap(find.text('已核对，另记一次'));
    await t.pumpAndSettle();
    expect(find.textContaining('相近记录有变化'), findsOneWidget);
    expect(vault.data, before);
    link.otherMedication = true;
    await t.tap(find.text('确认已用药'));
    await t.pumpAndSettle();
    expect(find.textContaining('另一位代管人'), findsOneWidget);
    expect(vault.data, before);
    await t.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('用药核对取消无草稿，连点和旧回调无效，重连失权隐藏实记', (t) async {
    final link = _Choices();
    addTearDown(link.close);
    repo = IdentityRepository(ApiClient(link), vault);
    final child = (await repo.letterChildren('owner', revision)).first;
    await t.pumpWidget(
      MaterialApp(home: MedicationPage(repo, child.target, child.label)),
    );
    await t.pumpAndSettle();
    final before = Map.of(vault.data);
    Future<VoidCallback> review() async {
      await t.enterText(find.byType(TextField).first, '星云虚构片');
      await t.enterText(find.byType(TextField).last, '2025-03-01 10:10:10');
      await t.tap(find.text('核对用药'));
      await t.pumpAndSettle();
      return t
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '确认已用药'))
          .onPressed!;
    }

    final stale = await review();
    expect(vault.data, before);
    await t.tap(find.text('取消'));
    await t.pumpAndSettle();
    stale();
    await t.pumpAndSettle();
    expect(vault.data, before);
    final commit = await review();
    commit();
    commit();
    await t.pumpAndSettle();
    commit();
    await t.pumpAndSettle();
    expect(find.textContaining('本机历史 · 1'), findsOneWidget);
    final saved = Map.of(vault.data);
    await t.ensureVisible(find.text('撤销误记'));
    await t.tap(find.text('撤销误记'));
    await t.pumpAndSettle();
    expect(vault.data, saved);
    await t.tap(find.text('取消'));
    await t.pumpAndSettle();
    expect(vault.data, saved);
    link.offline = true;
    await t.ensureVisible(find.text('撤销误记'));
    await t.tap(find.text('撤销误记'));
    await t.pumpAndSettle();
    expect(find.textContaining('星云虚构片'), findsNothing);
    link.offline = false;
    link.revoked = true;
    await t.tap(find.text('刷新核权'));
    await t.pumpAndSettle();
    expect(find.textContaining('星云虚构片'), findsNothing);
    IdentityRepository.sessionRevision.value++;
    await t.pumpAndSettle();
    expect(find.text('刷新核权'), findsNothing);
  });

  test('相近记录跨日双向含边界，超过一秒排除', () {
    final at = DateTime.utc(2025, 1, 2);
    for (final sign in [-1, 1]) {
      expect(
        nearbyMedication(at, at.add(Duration(seconds: 1800 * sign))),
        isTrue,
      );
      expect(
        nearbyMedication(at, at.add(Duration(seconds: 1801 * sign))),
        isFalse,
      );
    }
  });
  test('实际确认后才有稳定关联编号，过期快照与失去代管均禁止操作', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final link = _Choices();
    addTearDown(link.close);
    repo = IdentityRepository(ApiClient(link), vault);
    final kid = (await repo.letterChildren('owner', revision)).first;
    final first = await repo.medication(
      kid.target,
      kid.label,
      revision,
      () => true,
      expected: [],
      name: '虚构药',
      at: DateTime(2025),
    );
    expect(first.single['stockId'], isNull);
    final calls = <String>[];
    Future<List<Map<String, dynamic>>> check(List<Map<String, dynamic>> rows) =>
        repo.medication(
          kid.target,
          kid.label,
          revision,
          () => true,
          expected: rows,
          stockIndex: 0,
          stockOperation: (owner, id) async {
            expect(owner, 'owner');
            calls.add(id);
          },
        );
    final bound = await check(first);
    await expectLater(check(first), throwsA(isA<ApiFailure>()));
    await check(bound);
    expect(calls, [bound.single['stockId'], bound.single['stockId']]);
    link.revoked = true;
    await expectLater(check(bound), throwsStateError);
    expect(calls, hasLength(2));
  });
  test('本机用药串行防重、读回失败和撤权回滚、注销清除', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final link = _Choices();
    addTearDown(link.close);
    repo = IdentityRepository(ApiClient(link), vault);
    final kid = (await repo.letterChildren('owner', revision)).first;
    final scope = IdentityRepository.receiptScope.value;
    Future<List<Map<String, dynamic>>> save(
      List<Map<String, dynamic>>? before, {
      int? undo,
    }) => repo.medication(
      kid.target,
      kid.label,
      revision,
      () => scope == IdentityRepository.receiptScope.value,
      expected: before,
      name: '星云虚构片',
      at: DateTime(2025),
      undo: undo,
    );
    final empty = Map.of(vault.data);
    vault.afterWrite = () => link.revoked = true;
    await expectLater(save([]), throwsStateError);
    expect(vault.data, empty);
    link.revoked = false;
    final first = save([]);
    final conflict = expectLater(save([]), throwsA(isA<ApiFailure>()));
    final rows = await first;
    await conflict;
    expect(rows, hasLength(1));
    final original = Map.of(vault.data);
    for (final undo in <int?>[null, 0]) {
      vault.afterWrite = () => throw StateError('partial');
      await expectLater(save(rows, undo: undo), throwsStateError);
      expect(vault.data, original);
      vault.afterWrite = () =>
          vault.data.removeWhere((k, v) => v.contains('星云虚构片'));
      await expectLater(save(rows, undo: undo), throwsStateError);
      expect(vault.data, original);
    }
    vault.afterWrite = () => IdentityRepository.receiptScope.value++;
    await expectLater(save(rows, undo: 0), throwsA(isA<ApiFailure>()));
    expect(vault.data, original);
    final close = _Closure();
    addTearDown(close.close);
    await IdentityRepository(
      ApiClient(close),
      vault,
    ).decideClosure(const Decision(ticket: 'fixture', confirmed: true));
    expect(vault.data.values.any((v) => v.contains('星云虚构片')), isFalse);
  });

  Future<WeekBook> guide({
    String? expected,
    String? base,
    WeekNote? note,
    bool? hidden,
  }) => repo.weekBook(
    'owner',
    revision,
    active: () => true,
    expected: expected,
    base: base,
    note: note,
    hidden: hidden,
  );
  Future<WeekBook> setupBook() async {
    await repo.personalStage('owner', revision, select: PersonalStage.pregnant);
    return guide(expected: (await guide()).version, base: '2024-02-29');
  }

  test('孕周按自然日计算，拒绝无效日期、过期内容', () {
    expect(gestation('2024-02-29', '2024-03-06'), 6);
    expect(weekLabel(gestation('2024-02-29', '2024-03-07')), '1 周 0 天');
    expect(gestation('2023-12-31', '2024-01-01'), 1);
    expect(gestation('2024-03-01', '2024-02-29'), -1);
    expect(gestation('9999-12-31', '9999-12-31'), 0);
    for (final bad in [
      '2023-02-29',
      '1900-02-29',
      '2024-04-31',
      '0000-01-01',
      '2024-1-1',
    ]) {
      expect(() => guideDate(bad), throwsFormatException);
    }
    expect(guideAvailable(DateTime(2027, 6, 24)), isTrue);
    expect(guideAvailable(DateTime(2027, 6, 25)), isFalse);
  });
  test('损坏手册拒绝覆盖', () async {
    final old = await setupBook();
    final key = vault.data.keys.singleWhere(
      (k) => vault.data[k]!.contains('2024-02-29'),
    );
    final raw = vault.data[key]!;
    for (final name in ['bases', 'notes', 'version', 'hidden']) {
      final damaged = jsonEncode((jsonDecode(raw) as Map)..remove(name));
      vault.data[key] = damaged;
      await expectLater(
        guide(expected: old.version, base: '2024-03-01'),
        throwsStateError,
      );
      expect(vault.data[key], damaged);
    }
  });
  test('手册改期保留原日期，停用与重新开启拒绝旧写入', () async {
    final old = await setupBook();
    final a = await guide(
      expected: old.version,
      note: (subject: 'A', date: '2024-03-07', text: '手册私密甲'),
    );
    final b = await guide(
      expected: a.version,
      note: (subject: 'B', date: '2024-03-07', text: '手册私密乙'),
    );
    final next = await guide(expected: b.version, base: '2024-03-01');
    expect(next.bases, ['2024-02-29', '2024-03-01']);
    expect(next.notes.map((r) => r.base), everyElement('2024-02-29'));
    expect(next.notes.map((r) => r.note.subject), ['A', 'B']);
    final stopped = await guide(expected: next.version, hidden: true);
    await repo.personalStage('owner', revision, select: PersonalStage.period);
    await expectLater(guide(), throwsA(isA<ApiFailure>()));
    final log = await repo.cycleLog('owner', revision, active: () => true);
    expect(log.days, isEmpty);
    final file = cycleFile(
      [('2024-02-29', '2024-03-07')],
      log.days,
      {'2024-03-07'},
      {'结束日'},
    );
    expect(jsonDecode(file), {
      '2024-03-07': {'结束日': '2024-03-07'},
    });
    await repo.personalStage('owner', revision, select: PersonalStage.pregnant);
    await expectLater(
      guide(expected: stopped.version, hidden: false),
      throwsStateError,
    );
    expect((await guide()).hidden, isTrue);
    expect((await guide()).notes, next.notes);
  });
  test('手册拒绝换号、撤权、迟到写，写后失败回滚', () async {
    final old = await setupBook();
    final before = Map.of(vault.data);
    Future<WeekBook> write() =>
        guide(expected: old.version, base: '2024-03-01');
    await expectLater(
      repo.weekBook('other', revision, active: () => true),
      throwsA(isA<ApiFailure>()),
    );
    vault.afterWrite = () => throw StateError('模拟失败');
    await expectLater(write(), throwsStateError);
    expect(vault.data, before);
    vault.afterWrite = () {
      IdentityRepository.receiptScope.value++;
    };
    await expectLater(write(), throwsA(isA<ApiFailure>()));
    expect(vault.data, before);
    vault.data.remove(IdentityRepository.bindingKey);
    await expectLater(write(), throwsA(isA<ApiFailure>()));
  });
  Future<HealthLog> health({
    String? expected,
    String? original,
    String? date,
    List<String>? notes,
  }) => repo.healthLog(
    'owner',
    revision,
    active: () => true,
    expected: expected,
    original: original,
    date: date,
    notes: notes,
  );
  Future<HealthLog> addHealth([String day = '2024-02-29']) async => health(
    expected: (await health()).version,
    date: day,
    notes: ['', '独立睡眠', ''],
  );
  test('长期日历跨年、冲突、旧快照和暂停不丢原记录', () async {
    expect((await health()).days, isEmpty);
    final old = await addHealth();
    final next = await addHealth('2025-01-01');
    await expectLater(
      health(expected: old.version, original: '2024-02-29'),
      throwsStateError,
    );
    for (final day in ['2025-01-01', '2025-02-29']) {
      await expectLater(
        health(
          expected: next.version,
          original: '2024-02-29',
          date: day,
          notes: ['新', '', ''],
        ),
        throwsFormatException,
      );
    }
    expect((await health()).days, next.days);
    final moved = await health(
      expected: next.version,
      original: '2024-02-29',
      date: '2023-12-31',
      notes: ['新', '', ''],
    );
    await repo.personalStage('owner', revision, select: PersonalStage.off);
    await expectLater(
      health(expected: moved.version, original: '2023-12-31'),
      throwsStateError,
    );
    expect(
      (await health()).days.keys,
      unorderedEquals(['2025-01-01', '2023-12-31']),
    );
  });
  test('长期日历拒绝换号、撤权、写后失败和切家迟到写', () async {
    final saved = await addHealth();
    final before = Map.of(vault.data);
    Future<HealthLog> remove() =>
        health(expected: saved.version, original: '2024-02-29');
    await expectLater(
      repo.healthLog('other', revision, active: () => true),
      throwsA(isA<ApiFailure>()),
    );
    vault.afterWrite = () => throw StateError('failed');
    await expectLater(remove(), throwsStateError);
    expect(vault.data, before);
    vault.afterWrite = () {
      IdentityRepository.receiptScope.value++;
    };
    await expectLater(remove(), throwsA(isA<ApiFailure>()));
    expect(vault.data, before);
    vault.data.remove(IdentityRepository.bindingKey);
    await expectLater(remove(), throwsA(isA<ApiFailure>()));
  });
  testWidgets('损坏的日历不回显原始错误或覆盖正文', (t) async {
    await addHealth();
    final key = vault.data.keys.singleWhere(
      (k) => vault.data[k]!.contains('独立睡眠'),
    );
    vault.data[key] = '损坏私密原文';
    await t.pumpWidget(
      MaterialApp(home: Scaffold(body: PersonalTools('owner', repo))),
    );
    await t.tap(find.text('小家 · 个人工具'));
    await t.pumpAndSettle();
    await t.tap(find.text('长期个人健康日历'));
    await t.pumpAndSettle();
    expect(find.textContaining('损坏私密原文'), findsNothing);
    expect(find.textContaining('无法确认记录'), findsOneWidget);
    expect(vault.data[key], '损坏私密原文');
  });
  testWidgets('手册预览锁定日期，草稿不跨对象或日期，撤权隐藏', (t) async {
    await setupBook();
    await t.pumpWidget(
      MaterialApp(home: Scaffold(body: PersonalTools('owner', repo))),
    );
    Future<void> hit(String label) async {
      final f = find.text(label).last;
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await hit('小家 · 个人工具');

    await hit('孕周手册');
    final date = find.byKey(const ValueKey('guideDate'));
    final base = find.byKey(const ValueKey('guideBase'));
    await t.enterText(date, '2024-03-07');
    await t.pumpAndSettle();
    await t.enterText(base, '2024-03-01');
    await t.pumpAndSettle();
    await hit('预览日期影响');
    expect(t.widget<TextField>(date).enabled, isFalse);
    expect(t.widget<TextField>(base).enabled, isFalse);
    await hit('取消调整');
    expect((await guide()).bases, ['2024-02-29']);
    await t.enterText(find.byKey(const ValueKey('guideNote')), '手册私密草稿');
    await t.pumpAndSettle();
    expect(t.widget<TextField>(date).enabled, isFalse);
    expect(t.widget<TextField>(base).enabled, isFalse);
    await hit('查看对象 B');
    expect(find.text('正在查看对象 A'), findsOneWidget);
    IdentityRepository.sessionRevision.value++;
    await t.pumpAndSettle();
    expect(find.textContaining('手册私密草稿'), findsNothing);
    expect(find.text('正在查看对象 A'), findsNothing);
  });
  testWidgets('长期日历只显示所选月份，撤权关闭', (t) async {
    await addHealth();
    await addHealth('2025-01-01');
    await addHealth('2025-01-02');
    await t.pumpWidget(
      MaterialApp(home: Scaffold(body: PersonalTools('owner', repo))),
    );
    Future<void> hit(String label) async {
      final f = find.text(label).last;
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await hit('小家 · 个人工具');
    await hit('长期个人健康日历');
    expect(find.text('2025-01-01'), findsOneWidget);
    expect(find.text('2025-01-02'), findsOneWidget);
    expect(find.text('2024-02-29'), findsNothing);
    await hit('2024-02');
    await hit('2024-02-29');
    expect(find.text('独立睡眠'), findsOneWidget);
    IdentityRepository.sessionRevision.value++;
    await t.pumpAndSettle();
    expect(find.text('独立睡眠'), findsNothing);
  });
  const png =
      'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAUklEQVR4nO3PMQ0AAAgDMLQgDv8OhgQuviY10Mr0q568KgEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQGBywK9kHFpfO54dgAAAABJRU5ErkJggg==';
  Future<PreparationFolder> folder({
    String? expected,
    PreparationRecord? record,
    int? index,
  }) => repo.preparation(
    'owner',
    revision,
    active: () => true,
    expected: expected,
    index: index,
    record: record,
  );
  final fields = ['虚构问题', '样例', '0.1', 'mg', '私密来源', '2024-02-29', '私密笔记'];
  final record = PreparationRecord(fields, '');
  Future<String> prepare() async {
    await repo.personalStage(
      'owner',
      revision,
      select: PersonalStage.preparing,
    );
    return (await folder()).version;
  }

  test('本人备孕资料拒绝旧版本、换号、暂停重选前草稿和损坏内容', () async {
    final first = await prepare();
    final saved = await folder(expected: first, record: record);
    await expectLater(
      folder(expected: first, record: record),
      throwsStateError,
    );
    await expectLater(
      repo.preparation('other', revision, active: () => true),
      throwsA(isA<ApiFailure>()),
    );
    await repo.personalStage('owner', revision, select: PersonalStage.off);
    await expectLater(folder(), throwsA(isA<ApiFailure>()));
    await prepare();
    await expectLater(
      folder(expected: saved.version, index: 0),
      throwsStateError,
    );
    expect((await folder()).records.single.fields, fields);
    final key = vault.data.keys.singleWhere(
      (k) => vault.data[k]!.contains('私密来源'),
    );
    vault.data[key] = vault.data[key]!.replaceFirst('私密来源', '其他来源');
    final before = Map.of(vault.data);
    await expectLater(folder(), throwsFormatException);
    expect(vault.data, before);
  });
  test('写入过程中切家，回滚并拒绝旧请求', () async {
    final saved = await folder(expected: await prepare(), record: record);
    final before = Map.of(vault.data);
    vault.afterWrite = () {
      IdentityRepository.receiptScope.value++;
    };
    await expectLater(
      folder(expected: saved.version, index: 0),
      throwsA(isA<ApiFailure>()),
    );
    expect(vault.data, before);
    expect((await folder()).records.single.fields, fields);
  });
  test('数值、来源、日期及报告校验', () async {
    for (final (i, v) in [(2, 'NaN'), (3, ''), (4, ''), (5, '2027-02-29')]) {
      await expectLater(
        PreparationRecord([...fields]..[i] = v, '').validate(),
        throwsFormatException,
      );
    }
    await expectLater(
      PreparationRecord(fields, base64Encode([0, 1, 2])).validate(),
      throwsFormatException,
    );
    await expectLater(
      PreparationRecord(fields, 'A' * 5592412).validate(),
      throwsFormatException,
    );
  });
  testWidgets('大图写后失败保留原资料，删除清除图片，周期 JSON 不带报告', (t) async {
    await t.runAsync(() async {
      final saved = await folder(expected: await prepare(), record: record);
      final original = Map.of(vault.data);
      final bytes = Uint8List(4194304)..setAll(0, base64Decode(png));
      final photo = PreparationRecord(fields, base64Encode(bytes));
      vault.afterWrite = () {
        throw StateError('写后失败');
      };
      await expectLater(
        folder(expected: saved.version, record: photo, index: 0),
        throwsStateError,
      );
      expect(vault.data, original);
      final next = await folder(
        expected: saved.version,
        record: PreparationRecord(fields, png),
        index: 0,
      );
      expect(next.records.single.image, png);
      await repo.personalStage(
        'owner',
        revision,
        select: PersonalStage.pregnant,
      );
      final report = await repo.preparation(
        'owner',
        revision,
        active: () => true,
        report: true,
      );
      await repo.preparation(
        'owner',
        revision,
        active: () => true,
        report: true,
        expected: report.version,
        record: PreparationRecord(
          ['问题', '', '', '', '', '', ''],
          png,
          rows: [
            ['隐私项目', '1.5', 'mg'],
          ],
        ),
      );

      await repo.personalStage('owner', revision, select: PersonalStage.period);
      const date = '2024-02-29';
      final rows = await repo.periods(
        'owner',
        revision,
        expected: [],
        replacement: [(date, '')],
      );
      final log = await repo.cycleLog('owner', revision, active: () => true);
      await addHealth(date);
      final body = cycleFile(rows, log.days, {date}, {'开始日', '来源'});
      expect(jsonDecode(body), {
        date: {'开始日': date},
      });
      final version = await prepare();
      expect((await folder()).records.single.image, png);
      await folder(expected: version, index: 0);
      expect((await folder()).records, isEmpty);
      await repo.personalStage(
        'owner',
        revision,
        select: PersonalStage.pregnant,
      );
      final kept = await repo.preparation(
        'owner',
        revision,
        active: () => true,
        report: true,
      );
      expect(kept.records.single.image, png);
      expect(kept.records.single.checked!.single.first, '隐私项目');
      await repo.preparation(
        'owner',
        revision,
        active: () => true,
        report: true,
        expected: kept.version,
        index: 0,
      );
      expect(vault.data.values.join(), isNot(contains(png)));
    });
  });

  test('报告只取完整单行，保留精度，不把单列和参考范围拼接', () {
    expect(reportCandidates('甲 0.050 mg/L\n乙\n25\ng\n参考 3-5 mg\nBETA 2.0%'), [
      ['甲', '0.050', 'mg/L'],
      ['BETA', '2.0', '%'],
    ]);
    expect(
      reportCandidates(List.filled(21, '甲 1 mg').join('\n')),
      hasLength(20),
    );
  });
  testWidgets('孕期报告原图独立留存，拒绝跨号和过时写入，写后失效回滚', (t) async {
    await t.runAsync(() async {
      Future<void> stage(PersonalStage v) async {
        await repo.personalStage('owner', revision, select: v);
      }

      Future<PreparationFolder> reports({
        String? expected,
        List<List<String>>? rows,
        String owner = 'owner',
      }) => repo.preparation(
        owner,
        revision,
        active: () => true,
        report: true,
        expected: expected,
        record: rows == null
            ? null
            : PreparationRecord(
                ['问题', '', '', '', '', '', ''],
                png,
                rows: rows,
              ),
      );
      await stage(PersonalStage.pregnant);
      final first = await reports(
        expected: (await reports()).version,
        rows: [],
      );
      expect(first.records.single.image, png);
      expect(first.records.single.checked, isEmpty);
      final before = Map.of(vault.data);
      await expectLater(reports(owner: 'other'), throwsA(isA<ApiFailure>()));
      await expectLater(
        reports(
          expected: first.version,
          rows: [
            ['甲', '误', 'mg'],
          ],
        ),
        throwsFormatException,
      );
      for (final fail in [true, false]) {
        vault.afterWrite = () {
          if (fail) throw StateError('写后失败');
          IdentityRepository.receiptScope.value++;
        };
        await expectLater(
          reports(
            expected: first.version,
            rows: [
              ['甲', '0.5', 'mg'],
            ],
          ),
          fail ? throwsStateError : throwsA(isA<ApiFailure>()),
        );
        expect(vault.data, before);
      }
      await stage(PersonalStage.off);
      await expectLater(reports(), throwsA(isA<ApiFailure>()));
      await stage(PersonalStage.pregnant);
      await expectLater(
        reports(expected: first.version, rows: []),
        throwsStateError,
      );
      expect((await reports()).records.single.image, png);
    });
  });
  for (final report in [true, false]) {
    Future<void> select() async {
      await repo.personalStage(
        'owner',
        revision,
        select: report ? PersonalStage.pregnant : PersonalStage.preparing,
      );
    }

    for (final event in ['撤权', '切家', '暂停重选', '返回']) {
      testWidgets('$report 选图整页遮挡和迟到回调 · $event', (t) async {
        final result = Completer<Object?>();
        const channel = MethodChannel('yangyang/reminders');
        t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          (call) async => call.method == 'journalPhoto' ? result.future : null,
        );
        addTearDown(
          () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            channel,
            null,
          ),
        );
        await select();
        await t.pumpWidget(
          MaterialApp(home: Scaffold(body: PersonalTools('owner', repo))),
        );
        Future<void> hit(String label) async {
          final target = find.text(label);
          await Scrollable.ensureVisible(t.element(target), alignment: 0.5);
          await t.pumpAndSettle();
          await t.tap(target);
          await t.pumpAndSettle();
        }

        for (final l in [
          '小家 · 个人工具',
          report ? '打开检查报告' : '打开资料夹',
          report ? '添加检查报告' : '添加资料',
        ]) {
          await hit(l);
        }
        await t.enterText(find.byKey(const ValueKey('prep0')), '旧草稿');
        FocusManager.instance.primaryFocus?.unfocus();
        await t.pumpAndSettle();
        await hit('选择原报告');
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await t.pump();
        expect(find.text(report ? '当前入口 · 孕期' : '当前入口 · 备孕'), findsNothing);
        expect(find.text('旧草稿'), findsNothing);
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        if (event == '撤权') IdentityRepository.sessionRevision.value++;
        if (event == '切家') IdentityRepository.receiptScope.value++;
        if (event == '暂停重选') {
          await repo.personalStage(
            'owner',
            revision,
            select: PersonalStage.off,
          );
          await select();
        }
        if (event == '返回') await t.pageBack();
        await t.pumpAndSettle();
        result.complete(null);
        await t.pumpAndSettle();
        if (event == '暂停重选') await hit('重新核对并继续填写');
        expect(find.text('旧草稿'), findsNothing);
        if (event != '返回') expect(find.text('请返回后重新打开个人工具'), findsOneWidget);
      });
    }
  }
  final sample = ['少', '轻', '36.52', '未观察', '平静', '未测', '', '本人手记'];
  Future<CycleLog> diary({
    CycleLog? expected,
    Map<String, List<String>>? days,
    bool? predict,
  }) => repo.cycleLog(
    'owner',
    revision,
    active: () => true,
    expected: expected,
    days: days,
    predict: predict,
  );

  test('逐端点和逐字段导出，撤权、取消和写后失败清理', () async {
    final days = {'2024-02-29': sample, '2024-03-01': sample};
    final body = cycleFile(
      [('2024-01-31', '2024-02-29'), ('2024-03-01', '2024-03-02')],
      days,
      {'2024-02-29', '2024-03-01'},
      {'结束日', '体温（℃）'},
    );
    expect(jsonDecode(body), {
      '2024-02-29': {'结束日': '2024-02-29', '体温（℃）': '36.52'},
      '2024-03-01': {'体温（℃）': '36.52'},
    });
    final dir = await Directory.systemTemp.createTemp();
    addTearDown(() => dir.delete(recursive: true));
    final cache = await Directory('${dir.path}/share_plus').create();
    final names = <String>{};
    for (final mode in ['cancel', 'fail', 'revoke', 'success']) {
      var checks = 0;
      final run = deliverCycle(
        dir,
        body,
        () async => ++checks == 1 || mode != 'revoke',
        (file) async {
          expect(mode, isNot('revoke'));
          expect(await file.readAsString(), body);
          final name = file.uri.pathSegments.last;
          expect(names.add(name), isTrue);
          await file.copy('${cache.path}/$name');
          if (mode == 'fail') throw StateError('失败');
          return ShareResult(
            '',
            mode == 'cancel'
                ? ShareResultStatus.dismissed
                : ShareResultStatus.success,
          );
        },
      );
      if (mode == 'cancel' || mode == 'success') {
        expect(
          await run,
          mode == 'cancel'
              ? ShareResultStatus.dismissed
              : ShareResultStatus.success,
        );
      } else {
        await expectLater(run, throwsStateError);
      }
      expect(dir.listSync(), hasLength(1));
      expect(cache.listSync(), hasLength(mode == 'success' ? 1 : 0));
    }
    final orphan = await dir.createTemp('yy-local-json-');
    final keep = File('${cache.path}/other.json');
    await keep.writeAsString('other');
    final complete = File('${cache.path}/${names.last}');
    await complete.copy('${orphan.path}/${names.last}');
    final partial = File('${cache.path}/${names.first}');
    await partial.writeAsString('{');
    await complete.copy('${orphan.path}/${names.first}');
    await recoverCycleFiles(dir);
    expect(await orphan.exists(), isFalse);
    expect(await partial.exists(), isFalse);
    expect(await complete.readAsString(), body);
    for (final f in [complete, keep]) {
      await f.setLastModified(DateTime(2020));
    }
    await recoverCycleFiles(dir);
    expect(await complete.exists(), isFalse);
    expect(await keep.readAsString(), 'other');
  });
  test('提醒按本人保存，撤权拒绝核对，暂停重开不恢复', () async {
    Future<String?> read({String? set}) =>
        repo.cyclePrompt('owner', revision, active: () => true, set: set);
    await repo.personalStage('owner', revision, select: PersonalStage.period);
    expect(await read(), isNull);
    await expectLater(read(set: '25:00 测试'), throwsFormatException);
    await read(set: '12:34 虚构');
    await addHealth();
    expect(await read(), '12:34 虚构');
    final binding = vault.data.remove(IdentityRepository.bindingKey)!;
    await expectLater(read(), throwsA(isA<ApiFailure>()));
    vault.data[IdentityRepository.bindingKey] = binding;
    await repo.personalStage('owner', revision, select: PersonalStage.off);
    await expectLater(read(), throwsA(isA<ApiFailure>()));
    await repo.personalStage('owner', revision, select: PersonalStage.period);
    expect(await read(), isNull);
  });
  test('导出复核旧日历、观察版本、换号及页面失效', () async {
    await repo.personalStage('owner', revision, select: PersonalStage.period);
    await repo.cyclePrompt(
      'owner',
      revision,
      active: () => true,
      set: '10:00 本人',
    );
    var active = true;
    Future<String?> check() => repo.cyclePrompt(
      'owner',
      revision,
      active: () => active,
      snapshot: (rows: <PeriodDates>[], days: '{}'),
    );
    expect(await check(), '10:00 本人');
    active = false;
    await expectLater(check(), throwsA(isA<ApiFailure>()));
    active = true;
    final log = await diary(
      expected: await diary(),
      days: {'2024-02-29': sample},
    );
    await expectLater(check(), throwsStateError);
    await diary(expected: log, days: {});
    await repo.periods(
      'owner',
      revision,
      expected: [],
      replacement: [('2024-02-29', '')],
    );
    await expectLater(check(), throwsStateError);
    vault.data[IdentityRepository.bindingKey] = vault
        .data[IdentityRepository.bindingKey]!
        .replaceFirst(':owner', ':other');
    await expectLater(check(), throwsA(isA<ApiFailure>()));
    await repo.personalStage('other', revision, select: PersonalStage.period);
    expect(
      await repo.cyclePrompt('other', revision, active: () => true),
      isNull,
    );
  });
  test('自然日跨闰日和夏令时，漏记间隔排除，最新区间缺失不外推', () {
    const rows = [
      ('2024-03-31', ''),
      ('2024-02-29', ''),
      ('2024-01-31', ''),
      ('2023-12-31', ''),
    ];
    final log = (raw: '', days: <String, List<String>>{}, predict: true);
    expect(cycleTrend(rows, log).estimate, '2024-04-29 至 2024-05-01');
    log.days['2024-02-29'] = ['', '', '', '', '', '', '漏记', '本人'];
    expect(cycleTrend(rows, log).estimate, '2024-05-01 至 2024-05-01');
    log.days['2024-04-01'] = log.days.values.first;
    expect(cycleTrend(rows, log).estimate, isNull);
  });
  test('旧格式原字节不变，预测和观察独立，拒绝过期快照和损坏内容', () async {
    await repo.personalStage('owner', revision, select: PersonalStage.period);
    await repo.periods(
      'owner',
      revision,
      expected: [],
      replacement: [('2024-02-29', '')],
    );
    final old = vault.data.entries.singleWhere(
      (e) => e.value.contains('2024-02-29'),
    );
    expect(old.value, '[["2024-02-29",""]]');
    final empty = await diary();
    final saved = await diary(expected: empty, days: {'2024-03-01': sample});
    final enabled = await diary(expected: saved, predict: true);
    await expectLater(diary(expected: saved, days: {}), throwsStateError);
    expect((await diary(expected: enabled, predict: false)).days, saved.days);
    expect(vault.data[old.key], old.value);
    expect(await repo.periods('owner', revision), [('2024-02-29', '')]);
    final key = vault.data.keys.singleWhere(
      (k) => vault.data[k]!.contains('36.52'),
    );
    await diary(expected: saved, predict: true);
    vault.data[key] = 'broken';
    await expectLater(diary(expected: saved, days: {}), throwsFormatException);
    await repo.disableForecast('owner', revision, active: () => true);
    expect(vault.data[key], 'broken');
    vault.data[key] = saved.raw;
    expect((await diary()).predict, isFalse);
    vault.data[key] = 'broken';
    await repo.personalStage('owner', revision, select: PersonalStage.off);
    await expectLater(diary(), throwsA(isA<ApiFailure>()));
  });
  test('拒绝未来、滚日、缺来源、空项和无效温度，写入失败不改变旧值', () async {
    await repo.personalStage('owner', revision, select: PersonalStage.period);
    final empty = await diary();
    for (final data in [
      {'2023-02-29': sample},
      {'2999-01-01': sample},
      {
        '2024-01-01': [...sample]..last = '',
      },
      {
        '2024-01-01': [...sample]..[2] = 'NaN',
      },
      {
        '2024-01-01': ['', '', '', '', '', '', '', '本人'],
      },
    ]) {
      await expectLater(
        diary(expected: empty, days: data),
        throwsFormatException,
      );
    }
    vault.target = '.data';
    vault.failure = #write;
    await expectLater(
      diary(expected: empty, days: {'2024-01-01': sample}),
      throwsStateError,
    );
    expect((await diary()).days, isEmpty);
    vault.failure = null;
    final enabled = await diary(expected: empty, predict: true);
    vault.failure = #delete;
    await expectLater(
      diary(expected: enabled, predict: false),
      throwsStateError,
    );
    expect((await diary()).predict, isTrue);
  });
  for (final signal in [
    IdentityRepository.sessionRevision,
    IdentityRepository.receiptScope,
  ]) {
    test(
      '观察读取中${signal == IdentityRepository.sessionRevision ? "换号" : "切家或撤权"}，迟到修改不落盘',
      () async {
        await repo.personalStage(
          'owner',
          revision,
          select: PersonalStage.period,
        );
        final before = await diary();
        vault.delayKey = '.data';
        vault.delay = Completer<void>();
        final pending = diary(expected: before, days: {'2024-01-01': sample});
        await vault.pending.future;
        signal.value++;
        final delay = vault.delay!;
        vault.delay = null;
        delay.complete();
        await expectLater(pending, throwsA(isA<ApiFailure>()));
        expect(vault.data.values.join(), isNot(contains('36.52')));
      },
    );
  }
  test('移除绑定后拒绝读写，换成本机另一账号时没有原观察或预测', () async {
    await repo.personalStage('owner', revision, select: PersonalStage.period);
    final saved = await diary(
      expected: await diary(),
      days: {'2024-02-29': sample},
    );
    final enabled = await diary(expected: saved, predict: true);
    final binding = vault.data.remove(IdentityRepository.bindingKey)!;
    await expectLater(diary(), throwsA(isA<ApiFailure>()));
    await expectLater(
      diary(expected: enabled, days: {}),
      throwsA(isA<ApiFailure>()),
    );
    vault.data[IdentityRepository.bindingKey] = binding.replaceFirst(
      ':owner',
      ':other',
    );
    await repo.personalStage('other', revision, select: PersonalStage.period);
    final other = await repo.cycleLog('other', revision, active: () => true);
    expect(other.days, isEmpty);
    expect(other.predict, isFalse);
    await expectLater(
      repo.disableForecast('owner', revision, active: () => true),
      throwsA(isA<ApiFailure>()),
    );
    vault.data[IdentityRepository.bindingKey] = binding;
    expect((await diary()).days, saved.days);
    expect((await diary()).predict, isTrue);
  });
  test('检查前一天按本地自然日判断，拒绝缺时、滚日和带偏移输入', () {
    for (final invalid in [
      '',
      '2027-01-01',
      '2027-02-29 10:00',
      '2027-01-01 00:00Z',
      '2027-01-01 24:00',
    ]) {
      expect(checkMinute(invalid), isNull);
    }
    const dates = ['2027-01-01 10:00'];
    expect(checkTomorrow(dates, DateTime(2026, 12, 31, 23, 59)), isTrue);
    expect(checkTomorrow(dates, DateTime(2027)), isFalse);
    expect(checkTomorrow(dates, DateTime(2026, 12, 30)), isFalse);
  });
  test('改期和暂停重开使旧确认失效，原记录可查且不恢复提醒', () async {
    Future<void> stage(PersonalStage choice) async {
      await repo.personalStage('owner', revision, select: choice);
    }

    await stage(PersonalStage.pregnant);
    Future<CheckCalendar> read({
      String? expected,
      List<String>? times,
      bool history = false,
    }) => repo.checks(
      'owner',
      revision,
      active: () => true,
      expected: expected,
      replace: times,
      history: history,
    );
    final first = await repo.checks(
      'owner',
      revision,
      active: () => true,
      expected: (await read()).version,
      replace: ['2031-01-01 12:00'],
      remind: true,
    );
    final latest = await read(
      expected: first.version,
      times: ['2031-01-01 13:00'],
    );
    expect(latest.remind, isTrue);
    await expectLater(read(expected: first.version), throwsStateError);
    await expectLater(
      read(expected: latest.version, times: [...latest.times, ...latest.times]),
      throwsStateError,
    );
    await stage(PersonalStage.off);
    expect((await read(history: true)).times, latest.times);
    await expectLater(read(expected: latest.version), throwsStateError);
    await stage(PersonalStage.pregnant);
    await expectLater(read(expected: latest.version), throwsStateError);
    expect((await read()).remind, isFalse);
    await expectLater(
      repo.checks('owner', revision, active: () => false),
      throwsA(isA<ApiFailure>()),
    );
    await expectLater(
      repo.checks('other', revision, active: () => true),
      throwsA(isA<ApiFailure>()),
    );
  });
  test('损坏检查记录不阻止暂停，不覆盖原值', () async {
    await repo.personalStage('owner', revision, select: PersonalStage.pregnant);
    final first = await repo.checks('owner', revision, active: () => true);
    await repo.checks(
      'owner',
      revision,
      active: () => true,
      expected: first.version,
      replace: ['2031-01-01 12:00'],
      remind: true,
    );
    final key = vault.data.keys.singleWhere((k) => k.endsWith('.data'));
    vault.data[key] = '{';
    await repo.personalStage('owner', revision, select: PersonalStage.off);
    expect(await repo.personalStage('owner', revision), PersonalStage.off);
    await expectLater(
      repo.checks('owner', revision, active: () => true, history: true),
      throwsFormatException,
    );
    expect(vault.data[key], '{');
  });
  testWidgets('关闭时分类隔离损坏记录，只读回看不恢复阶段，切家清空', (t) async {
    await repo.personalStage('owner', revision, select: PersonalStage.period);
    await repo.periods(
      'owner',
      revision,
      expected: [],
      replacement: [('2024-01-01', '')],
    );
    final key = vault.data.keys.singleWhere((k) => k.endsWith('.data'));
    await repo.personalStage('owner', revision, select: PersonalStage.pregnant);
    await repo.periods(
      'owner',
      revision,
      timer: TimerKind.movement,
      expected: [],
      replacement: [('2024-01-02 11:00:00', '')],
    );
    await repo.letters('owner', revision, expected: [], body: '风筝');
    await repo.personalStage('owner', revision, select: PersonalStage.off);
    await expectLater(
      repo.periods(
        'owner',
        revision,
        history: true,
        replacement: [],
        expected: [('2024-01-01', '')],
      ),
      throwsA(isA<ApiFailure>()),
    );
    vault.data[key] = '{';
    final before = Map.of(vault.data);
    await t.pumpWidget(
      MaterialApp(home: Scaffold(body: PersonalTools('owner', repo))),
    );
    for (final label in ['小家 · 个人工具', '只读查看原记录']) {
      await t.ensureVisible(find.text(label));
      await t.tap(find.text(label));
      await t.pumpAndSettle();
    }
    expect(find.text('经期记录 · 无法读取'), findsOneWidget);
    expect(find.textContaining('风筝'), findsOneWidget);
    expect(find.textContaining('2024-01-02'), findsOneWidget);
    expect(vault.data, before);
    IdentityRepository.receiptScope.value++;
    await t.pumpAndSettle();
    expect(find.textContaining('风筝'), findsNothing);
    expect(find.textContaining('2024-01-02'), findsNothing);
  });

  testWidgets('同名切家清除原确认，同时间安排逐项编号，撤权失败后不重发', (t) async {
    final link = _Arrangements();
    addTearDown(link.close);
    repo = IdentityRepository(ApiClient(link), vault);
    await t.pumpWidget(
      MaterialApp(home: Scaffold(body: PersonalTools('owner', repo))),
    );
    Future<void> tap(String label) async {
      final f = find.text(label).last;
      await Scrollable.ensureVisible(t.element(f), alignment: .5);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await tap('小家 · 个人工具');
    await tap('联网核对我发出的陪同');
    await tap('核对 · 同名 · family-a');
    expect(find.text('安排编号 · 11111111'), findsOneWidget);
    expect(find.text('安排编号 · 22222222'), findsOneWidget);
    await tap('取消陪同');
    await tap('核对 · 同名 · family-b');
    expect(find.text('确认取消陪同'), findsNothing);
    expect(find.textContaining('本地时间 · family-a'), findsNothing);
    await tap('取消陪同');
    await tap('确认取消陪同');
    expect(find.textContaining('未能核实安排'), findsOneWidget);
    expect(find.textContaining('安排编号'), findsNothing);
    expect(link.calls, ['family-a/read', 'family-b/read', 'family-b/cancel']);
  });

  test('常用记录按授权隔离，跨日追加、冲突和写后失败保护原历史', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final link = _Choices();
    addTearDown(link.close);
    var now = DateTime(2026, 12, 31, 23, 59);
    repo = IdentityRepository(ApiClient(link), vault, eventClock: () => now);
    var owner = 'owner';
    Future<LetterChild> first() async =>
        (await repo.letterChildren(owner, revision)).first;
    final a = await first();
    Future<List<CustomEvent>> read(LetterChild child) =>
        repo.customEvents(owner, revision, child, active: () => true);
    Future<List<CustomEvent>> save(
      String name,
      int count, {
      bool create = true,
    }) => repo.customEvents(
      owner,
      revision,
      a,
      active: () => true,
      append: (name: name, create: create, version: count),
    );
    for (final name in ['  ', '阅读', '喂养']) {
      await expectLater(save(name, 0), throwsArgumentError);
    }
    final pending = save(' 洗澡 ', 0);
    await expectLater(save('洗澡', 0), throwsStateError);
    expect((await pending).single.name, '洗澡');
    await expectLater(save('洗澡', 1), throwsStateError);
    final prior = await save('散步', 1);
    expect(prior.first.time, now);
    now = DateTime(2027, 1, 1, 0, 1);
    final next = await save('洗澡', 2, create: false);
    expect(next.take(2), prior);
    expect(next.last.time, now);
    expect(next.map((e) => e.name), ['洗澡', '散步', '洗澡']);
    expect(
      await read((await repo.letterChildren(owner, revision)).last),
      isEmpty,
    );
    final snapshot = Map.of(vault.data);
    vault.afterWrite = () => link.revoked = true;
    await expectLater(save('游泳', 3), throwsStateError);
    expect(vault.data, snapshot);
    await expectLater(read(a), throwsStateError);
    link.revoked = false;
    vault.afterWrite = () => throw StateError('write');
    await expectLater(save('游泳', 3), throwsStateError);
    expect(vault.data, snapshot);
    link.grant = 'new';
    expect(await read(await first()), isEmpty);
    link.grant = 'grant-a';
    link.home = 'family-0002';
    expect(await read(await first()), isEmpty);
    link.home = 'family-0001';
    void bind(String id) {
      owner = id;
      vault.data[IdentityRepository.bindingKey] =
          '${sha256.convert(utf8.encode('fixture'))}:$id';
    }

    bind('other');
    expect(await read(a), isEmpty);
    await save('玩水', 0);
    bind('owner');
    expect(await read(a), next);
    final close = _Closure();
    addTearDown(close.close);
    await IdentityRepository(
      ApiClient(close),
      vault,
    ).decideClosure(const Decision(ticket: 'fixture', confirmed: true));
    expect(vault.data.values.join(), isNot(contains('洗澡')));
    expect(vault.data.values.join(), contains('玩水'));
  });

  testWidgets('首页只展示选定的快捷入口，设置和记录分别打开', (t) async {
    final link = _Choices();
    addTearDown(link.close);
    repo = IdentityRepository(ApiClient(link), vault);
    Future<void> open(Widget page) async {
      await t.pumpWidget(MaterialApp(home: page));
      await t.pumpAndSettle();
    }

    await open(ChildHomePage(repo, 'owner'));
    expect(find.text('显示心情'), findsOneWidget);
    expect(find.text('孩子的常用入口'), findsOneWidget);
    expect(find.text('常用记录'), findsNothing);
    await t.tap(find.text('显示心情'));
    await t.pumpAndSettle();
    await open(
      Scaffold(body: ChildHome(repo, 'owner', mode: ChildHomeMode.pinned)),
    );
    expect(find.text('心情'), findsOneWidget);
    for (final title in ['显示心情', '调整常用入口', '按人选择首页', '常用记录']) {
      expect(find.text(title), findsNothing);
    }
    await open(ChildHomePage(repo, 'owner', records: true));
    expect(find.text('本人 · 记录排便'), findsOneWidget);
    expect(find.textContaining('档案 1 ·'), findsOneWidget);
    expect(find.text('显示心情'), findsNothing);
  });

  testWidgets('切换档案分别保留常用记录草稿，旧按钮和重复点击无效', (t) async {
    final link = _Choices();
    addTearDown(link.close);
    repo = IdentityRepository(ApiClient(link), vault);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: ChildHome(repo, 'owner')),
        ),
      ),
    );
    await t.pumpAndSettle();
    Future<void> tap(Finder f) async {
      await t.ensureVisible(f);
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await tap(find.text('常用记录'));
    await tap(
      find.ancestor(
        of: find.textContaining("档案 1 ·"),
        matching: find.byType(OutlinedButton),
      ),
    );
    await t.enterText(find.byType(TextField), '洗澡');
    final old = t
        .widget<FilledButton>(find.widgetWithText(FilledButton, '新建并记一次'))
        .onPressed!;
    await tap(
      find.ancestor(
        of: find.textContaining('档案 2 ·'),
        matching: find.byType(OutlinedButton),
      ),
    );
    old();
    await t.pumpAndSettle();
    expect(find.text('洗澡'), findsNothing);
    await tap(
      find.ancestor(
        of: find.textContaining("档案 1 ·"),
        matching: find.byType(OutlinedButton),
      ),
    );
    expect(find.text('洗澡'), findsOneWidget);
    await tap(
      find.ancestor(
        of: find.textContaining('档案 2 ·'),
        matching: find.byType(OutlinedButton),
      ),
    );
    await t.enterText(find.byType(TextField), '散步');
    final save = t
        .widget<FilledButton>(find.widgetWithText(FilledButton, '新建并记一次'))
        .onPressed!;
    save();
    save();
    await t.pumpAndSettle();
    expect(find.textContaining('第 2 次'), findsNothing);
    IdentityRepository.receiptScope.value++;
    await t.pumpAndSettle();
    expect(find.textContaining('散步'), findsNothing);
  });

  testWidgets('调整入口旧回调不能覆盖新选择或跨家打开私人页面', (t) async {
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: ChildHome(repo, 'owner')),
        ),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.text('调整常用入口'));
    await t.pumpAndSettle();
    final old = t
        .widget<FilterChip>(find.widgetWithText(FilterChip, '显示心情'))
        .onSelected!;
    old(true);
    old(false);
    await t.pumpAndSettle();
    old(false);
    await t.pumpAndSettle();
    final open = t
        .widget<ActionChip>(find.widgetWithText(ActionChip, '心情'))
        .onPressed!;
    IdentityRepository.receiptScope.value++;
    open();
    await t.pumpAndSettle();
    expect(find.text('私人日记'), findsNothing);
    expect(find.text('心情'), findsNothing);
  });

  test('个人快捷入口无孩子也能保存，并发冲突、重复、切家回滚与换号隔离', () async {
    Future<PersonalLinks> read(String owner) =>
        repo.personalLinks(owner, revision, active: () => true);
    Future<PersonalLinks> save(
      PersonalLinks before,
      bool mood,
      bool anniversary,
    ) => repo.personalLinks(
      'owner',
      revision,
      active: () => true,
      expected: before,
      mood: mood,
      anniversary: anniversary,
    );
    final initial = await read('owner');
    final first = save(initial, true, false);
    await expectLater(save(initial, false, true), throwsStateError);
    final saved = await first;
    expect(await save(initial, true, false), saved);
    final snapshot = Map.of(vault.data);
    vault.afterWrite = () => IdentityRepository.receiptScope.value++;
    await expectLater(save(saved, true, true), throwsA(isA<ApiFailure>()));
    expect(vault.data, snapshot);
    vault.data[IdentityRepository.bindingKey] =
        '${sha256.convert(utf8.encode('fixture'))}:other';
    expect(await read('other'), initial);
    await expectLater(read('owner'), throwsA(isA<ApiFailure>()));
  });

  test('同一档案隐藏喂养只改显示，撤权回滚，换授权不继承', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final link = _Choices();
    addTearDown(link.close);
    repo = IdentityRepository(ApiClient(link), vault);
    Future<Map<LetterChild, HomeChoice>> read() =>
        repo.homeChoices('owner', revision, settings: true);
    final rows = await read();
    final a = rows.keys.first;
    Future<HomeChoice> save(HomeChoice before, bool hidden) => repo.homeChoice(
      'owner',
      revision,
      a,
      active: () => true,
      expected: before,
      choose: HomeEntry.feeding,
      hidden: hidden,
    );
    final first = await save(rows[a]!, false);
    await repo.customEvents(
      'owner',
      revision,
      a,
      active: () => true,
      append: (name: '洗澡', create: true, version: 0),
    );
    final hidden = await save(first, true);
    expect(await save(first, true), hidden);
    expect((await read())[a]!.hidden, isTrue);
    expect((await read()).values.last.hidden, isFalse);
    link.home = 'family-0002';
    expect((await read()).values.first.entry, isNull);
    link.home = 'family-0001';
    final snapshot = Map.of(vault.data);
    vault.afterWrite = () => link.revoked = true;
    await expectLater(save(hidden, false), throwsStateError);
    expect(vault.data, snapshot);
    link.revoked = false;
    link.grant = 'new';
    expect((await read()).values.first.entry, isNull);
    link.grant = 'grant-a';
    expect((await save(hidden, false)).entry, HomeEntry.feeding);
    expect(
      (await repo.customEvents(
        'owner',
        revision,
        a,
        active: () => true,
      )).single.name,
      '洗澡',
    );
  });

  test('首页选择按人、家庭、档案和授权分开，改序不串档且并发不覆盖', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final link = _Choices();
    addTearDown(link.close);
    repo = IdentityRepository(ApiClient(link), vault);
    String owner = 'owner';
    Future<Map<LetterChild, HomeChoice>> read() =>
        repo.homeChoices(owner, revision, settings: true);
    Future<HomeChoice> save(
      LetterChild child,
      HomeChoice before,
      HomeEntry entry,
    ) => repo.homeChoice(
      owner,
      revision,
      child,
      expected: before,
      choose: entry,
      active: () => true,
    );
    final original = await read();
    final a = original.keys.first, b = original.keys.last;
    final empty = original[a]!;
    final first = save(a, empty, HomeEntry.reading);
    await expectLater(save(a, empty, HomeEntry.feeding), throwsStateError);
    final saved = await first;
    expect(await save(a, empty, HomeEntry.reading), saved);
    await save(b, empty, HomeEntry.feeding);
    link.reverse = true;
    link.version++;
    final reordered = await read();
    expect(reordered.values.first.entry, HomeEntry.feeding);
    expect(reordered.values.last, saved);
    await expectLater(save(a, saved, HomeEntry.feeding), throwsStateError);
    link.home = 'family-0002';
    expect((await read()).values.every((v) => v == empty), isTrue);
    await save((await read()).keys.last, empty, HomeEntry.feeding);
    link.home = 'family-0001';
    expect((await read()).values.last, saved);
    owner = 'other';
    await expectLater(read(), throwsA(isA<ApiFailure>()));
    vault.data[IdentityRepository.bindingKey] =
        '${sha256.convert(utf8.encode('fixture'))}:other';
    expect((await read()).values.last, empty);
    await save((await read()).keys.last, empty, HomeEntry.feeding);
    owner = 'owner';
    vault.data[IdentityRepository.bindingKey] =
        '${sha256.convert(utf8.encode('fixture'))}:owner';
    expect((await read()).values.last, saved);
    final snapshot = Map.of(vault.data);
    vault.afterWrite = () => link.revoked = true;
    await expectLater(
      save(reordered.keys.last, saved, HomeEntry.feeding),
      throwsStateError,
    );
    expect(vault.data, snapshot);
    expect(await read(), isEmpty);
    link.revoked = false;
    link.grant = 'replacement';
    expect((await read()).values.last, empty);
    final close = _Closure();
    addTearDown(close.close);
    await IdentityRepository(
      ApiClient(close),
      vault,
    ).decideClosure(const Decision(ticket: 'fixture', confirmed: true));
    expect(vault.data.values.any((v) => v.contains('"reading"')), isFalse);
    expect(vault.data.values.any((v) => v.contains('"feeding"')), isTrue);
  });

  testWidgets('选择孩子、收起、切家和后台使旧首页按钮失效', (t) async {
    final link = _Choices();
    addTearDown(link.close);
    repo = IdentityRepository(ApiClient(link), vault);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: ChildHome(repo, 'owner')),
        ),
      ),
    );
    await t.pumpAndSettle();
    Future<void> tap(Finder f) async {
      await t.ensureVisible(f);
      await t.tap(f);
      await t.pumpAndSettle();
    }

    for (final action in ['切换', '收起', '切家', '后台']) {
      if (find.text('按人选择首页').evaluate().isNotEmpty) {
        await tap(find.text('按人选择首页'));
      }
      await tap(find.byType(OutlinedButton).first);
      final old = t
          .widget<ChoiceChip>(find.byType(ChoiceChip).first)
          .onSelected!;
      switch (action) {
        case '切换':
          await tap(
            find.ancestor(
              of: find.textContaining('档案 2 ·'),
              matching: find.byType(OutlinedButton),
            ),
          );
        case '收起':
          await tap(find.text('收起设置'));
        case '切家':
          IdentityRepository.receiptScope.value++;
        case '后台':
          t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      }
      old(true);
      await t.pumpAndSettle();
      expect(await repo.homeChoices('owner', revision), isEmpty);
    }
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
  });

  test('第一次按本人和授权隔离，补记校验、重复、取消与撤权回滚', () async {
    final link = _Choices();
    addTearDown(link.close);
    repo = IdentityRepository(ApiClient(link), vault);
    final children = await repo.letterChildren('owner', revision);
    final a = children.first;
    Future<List<FirstMoment>> run({
      String owner = 'owner',
      LetterChild? child,
      FirstMoment? change,
    }) => repo.firstMoments(
      owner,
      revision,
      child ?? a,
      active: () => true,
      change: change,
    );
    const bag = FirstMoment('2024-02-29', '第一次背起小书包', true);
    for (final day in ['2023-02-29', '2024-04-31', '2999-01-01', '2024-2-2']) {
      await expectLater(
        run(change: FirstMoment(day, '鞋', true)),
        throwsFormatException,
      );
    }
    await Future.wait([run(change: bag), run(change: bag)]);
    expect((await run()).single.marked, isTrue);
    expect(await run(child: children.last), isEmpty);
    await expectLater(run(owner: 'other'), throwsA(anything));
    void bind(String name) {
      vault.data[IdentityRepository.bindingKey] =
          '${sha256.convert(utf8.encode("fixture"))}:$name';
    }

    bind('other');
    expect(await run(owner: 'other'), isEmpty);
    await run(owner: 'other', change: bag);
    bind('owner');
    await run(change: bag.toggle);
    bind('other');
    expect((await run(owner: 'other')).single.marked, isTrue);
    bind('owner');
    expect((await run()).single.title, bag.title);
    expect((await run()).single.marked, isFalse);
    vault.afterWrite = () {
      link.grant = 'new';
    };
    await expectLater(run(change: bag), throwsStateError);
    expect(
      await run(child: (await repo.letterChildren('owner', revision)).first),
      isEmpty,
    );
    link.grant = 'grant-a';
    expect((await run()).single.marked, isFalse);
  });
  test('同名档案的并发提交、重复、换号与重授权隔离', () async {
    final link = _Choices();
    addTearDown(link.close);
    repo = IdentityRepository(ApiClient(link), vault);
    final children = await repo.letterChildren('owner', revision);
    final a = children.first, b = children.last;
    Future<List<String>> read(LetterChild child) =>
        repo.birthStories('owner', revision, child, active: () => true);
    Future<List<String>> write(List<String> before, String body) =>
        repo.birthStories(
          'owner',
          revision,
          a,
          active: () => true,
          expected: before,
          body: body,
        );
    final first = write([], '晨光');
    final second = write([], '另一个版本');
    await expectLater(second, throwsStateError);
    expect(await first, ['晨光']);
    await expectLater(write(['晨光'], '晨光'), throwsStateError);
    expect(await read(b), isEmpty);
    await expectLater(
      repo.birthStories('other', revision, a, active: () => true),
      throwsA(anything),
    );
    link.version++;
    await expectLater(read(a), throwsStateError);
    expect(await read((await repo.letterChildren('owner', revision)).first), [
      '晨光',
    ]);
    link.grant = 'new';
    await expectLater(read(a), throwsStateError);
    expect(
      await read((await repo.letterChildren('owner', revision)).first),
      isEmpty,
    );
    link.home = 'family-0002';
    await expectLater(read(a), throwsStateError);
  });

  test('写后撤权或切家恢复原值，注销清除失权档案且不影响他人', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final link = _Choices();
    addTearDown(link.close);
    repo = IdentityRepository(ApiClient(link), vault);
    final child = (await repo.letterChildren('owner', revision)).first;
    Future<List<String>> write(List<String> before, String text) =>
        repo.birthStories(
          'owner',
          revision,
          child,
          active: () => true,
          expected: before,
          body: text,
        );
    final empty = Map.of(vault.data);
    vault.afterWrite = () => link.revoked = true;
    await expectLater(write([], '失败'), throwsStateError);
    expect(vault.data, empty);
    link.revoked = false;
    final saved = await write([], '原始故事');
    final original = Map.of(vault.data);
    vault.afterWrite = () => IdentityRepository.receiptScope.value++;
    await expectLater(write(saved, '失败'), throwsA(isA<ApiFailure>()));
    expect(vault.data, original);
    vault.afterWrite = () => link.revoked = true;
    await expectLater(write(saved, '撤权'), throwsStateError);
    expect(vault.data, original);
    await expectLater(
      repo.storyLetters('owner', revision, child, active: () => true),
      throwsStateError,
    );
    final close = _Closure();
    addTearDown(close.close);
    vault.data['other.data'] = '其他故事';
    await IdentityRepository(
      ApiClient(close),
      vault,
    ).decideClosure(const Decision(ticket: 'fixture', confirmed: true));
    expect(vault.data.values.any((s) => s.contains('原始故事')), isFalse);
    expect(vault.data['other.data'], '其他故事');
  });

  testWidgets('同名切换保留原草稿，新授权不能回看旧信或草稿', (t) async {
    final link = _Choices();
    addTearDown(link.close);
    repo = IdentityRepository(ApiClient(link), vault);
    final children = await repo.letterChildren('owner', revision);
    final rows = await repo.letters(
      'owner',
      revision,
      expected: [],
      body: '原信',
    );
    await repo.letters(
      'owner',
      revision,
      expected: rows,
      index: 0,
      child: children.first,
    );
    await t.pumpWidget(MaterialApp(home: BirthStory(repo, 'owner')));
    await t.pumpAndSettle();
    Future<void> tap(String label) async {
      await t.ensureVisible(find.text(label));
      await t.tap(find.text(label));
      await t.pumpAndSettle();
    }

    await tap(children.first.label);
    await t.enterText(find.byType(TextField), '甲的草稿');
    await tap(children.last.label);
    expect(find.text('甲的草稿'), findsNothing);
    await tap('查看本人已关联的信件');
    expect(find.textContaining('原信'), findsNothing);
    await tap(children.first.label);
    expect(find.text('甲的草稿'), findsOneWidget);
    await tap('查看本人已关联的信件');
    expect(find.textContaining('原信'), findsOneWidget);
    link.grant = 'new';
    await tap('重新查找已有档案');
    await tap(children.first.label);
    expect(find.text('甲的草稿'), findsNothing);
    await tap('查看本人已关联的信件');
    expect(find.textContaining('原信'), findsNothing);
  });
  test('同名按完整标识关联，切家、换授权、撤权和名册变化拒绝原选择', () async {
    final choices = _Choices();
    addTearDown(choices.close);
    repo = IdentityRepository(ApiClient(choices), vault);
    final rows = await repo.letters(
      'owner',
      revision,
      expected: [],
      body: '原信',
    );
    final child = (await repo.letterChildren('owner', revision)).last;
    Future<List<BabyLetter>> link() =>
        repo.letters('owner', revision, expected: rows, index: 0, child: child);
    choices.version++;
    await expectLater(link(), throwsStateError);
    choices.version--;
    choices.home = 'family-0002';
    await expectLater(link(), throwsStateError);
    choices.home = 'family-0001';
    choices.grant = 'grant-b';
    await expectLater(link(), throwsStateError);
    choices.grant = 'grant-a';
    choices.revoked = true;
    await expectLater(link(), throwsStateError);
    choices.revoked = false;
    final linked = await link();
    expect(linked.single.target, 'family-0001/child-0002/grant-a-2');
    choices.revoked = true;
    expect((await repo.letters('owner', revision)).single.body, '原信');
    expect(
      await repo.letters('owner', revision, expected: linked, index: 0),
      rows,
    );
  });
  for (final signal in [
    IdentityRepository.receiptScope,
    IdentityRepository.sessionRevision,
  ]) {
    test(
      '迟到读写保留原信 · ${signal == IdentityRepository.receiptScope ? '切家' : '换号'}',
      () async {
        final rows = await repo.letters(
          'owner',
          revision,
          expected: [],
          body: '原信',
        );
        vault.delayKey = '.data';
        vault.delay = Completer<void>();
        final read = repo.letters('owner', revision);
        await vault.pending.future;
        final write = repo.letters(
          'owner',
          revision,
          expected: rows,
          body: '迟到',
        );
        signal.value++;
        vault.delay!.complete();
        vault.delay = null;
        await Future.wait([
          for (final f in [read, write])
            expectLater(f, throwsA(isA<ApiFailure>())),
        ]);
        expect(
          await repo.letters('owner', IdentityRepository.sessionRevision.value),
          rows,
        );
      },
    );
  }
  test('信件保存失败和旧选择不覆盖原信，暂停后不恢复提醒', () async {
    Future<List<BabyLetter>> save(List<BabyLetter> rows) =>
        repo.letters('owner', revision, expected: rows, body: '原信');
    final rows = await save([]);
    expect(rows.single.body, '原信');
    await expectLater(save([]), throwsStateError);
    vault.target = '.data';
    vault.failure = #write;
    await expectLater(save(rows), throwsStateError);
    vault.failure = null;
    await repo.personalStage('owner', revision, select: PersonalStage.pregnant);
    await repo.letterReminder('owner', revision, enable: true);
    expect(await repo.letterReminder('owner', revision), isTrue);
    await repo.personalStage('owner', revision, select: PersonalStage.off);
    await repo.personalStage('owner', revision, select: PersonalStage.pregnant);
    expect(await repo.letterReminder('owner', revision), isFalse);
    expect(await repo.letters('owner', revision), rows);
    vault.delay = Completer<void>();
    final pending = repo.letterReminder('owner', revision, enable: true);
    await vault.pending.future;
    IdentityRepository.receiptScope.value++;
    vault.delay!.complete();
    await expectLater(pending, throwsA(isA<ApiFailure>()));
    vault.delay = null;
    expect(await repo.letterReminder('owner', revision), isFalse);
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
    await addHealth();
    await folder(expected: await prepare(), record: record);
    await closing.personalStage(
      'owner',
      revision,
      select: PersonalStage.pregnant,
    );
    final start = await setupBook();
    await guide(
      expected: start.version,
      note: (subject: 'A', date: '2024-03-07', text: '注销手册样例'),
    );
    expect(vault.data.values.any((s) => s.contains('注销手册样例')), isTrue);
    final empty = await closing.checks('owner', revision, active: () => true);
    await closing.checks(
      'owner',
      revision,
      active: () => true,
      expected: empty.version,
      replace: ['2031-01-01 12:00'],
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
    final observed = await diary(
      expected: await diary(),
      days: {'2024-01-01': sample},
    );
    await diary(expected: observed, predict: true);
    vault.data['other.data'] = 'keep';
    vault.data['other.entry'] = 'preparing';
    await closing.decideClosure(
      const Decision(ticket: 'fixture', confirmed: true),
    );
    expect(vault.data.values.any((s) => s.contains('注销手册样例')), isFalse);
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

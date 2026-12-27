import 'package:yangyang/features/local_draft.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/assistant.dart';
import 'package:yangyang/features/chat_service.dart';
import 'package:yangyang/features/chat_settings.dart';
import 'package:yangyang/features/chat_vault.dart'
    show ChatVault, UsageLedger, MonthlyBudget, BudgetStop;
import 'package:yangyang/features/chat_usage.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/features/reminders.dart'
    show alerts, todoPermissionIssue;

class _SlowOwner implements IdentityRepository {
  final ready = Completer<String?>();
  @override
  Future<String?> diaryOwner() => ready.future;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const owner = 'YY0000000001', model = 'deepseek-ai/DeepSeek-V4.1-Flash';
  const fake = 'sk-unit-fake-12345';
  const question = '用两句话写一场春雨', reply = '春雨轻落。花开了。', next = '把第二句改成问句';
  late IdentityRepository repo;
  late ChatConnection connection;
  late bool eligible;
  int version = 0;
  bool duplicateName = false;
  bool missingScope = false;
  int rosterVersion = 1;
  bool shared = true;
  bool offline = false;
  int checks = 0;
  late String currentOwner;
  late int status;
  late String responseText;
  late List<Request> requests;
  Completer<void>? gate, authGate;
  Map body(Request request) =>
      jsonDecode(utf8.decode(request.bodyBytes)) as Map;
  MockClient createClient() => MockClient((request) async {
    requests.add(request);
    if (status == 408) {
      throw TimeoutException('fixture');
    }
    await gate?.future;
    return Response.bytes(
      utf8.encode(
        jsonEncode(
          status == 200
              ? {
                  'choices': [
                    {
                      'message': {'content': responseText},
                    },
                  ],
                }
              : {'error': fake},
        ),
      ),
      status,
    );
  });
  Future<ChatChoice> configure({bool test = false}) =>
      connection.configure(model, fake, adultConsent: true, test: test);
  setUp(() {
    responseText = reply;
    duplicateName = false;
    missingScope = false;
    shared = true;
    rosterVersion = 1;
    offline = false;
    checks = 0;
    eligible = true;
    currentOwner = owner;
    status = 200;
    requests = [];
    gate = null;
    authGate = null;
    FlutterSecureStorage.setMockInitialValues({
      IdentityRepository.sessionKey: 'fixture',
      IdentityRepository.bindingKey:
          '${sha256.convert(utf8.encode("fixture"))}:$owner',
    });
    final local = MockClient((request) async {
      if (request.url.path == '/v1/spaces') {
        if (missingScope) throw const ApiFailure('offline');
        return Response(
          jsonEncode(
            LocalFamilies(
              items: [
                const LocalFamily(
                  familyId: 'private',
                  member: 'me',
                  name: 'home',
                  names: 'fixture',
                ),
                LocalFamily(
                  familyId: 'other',
                  member: 'else',
                  name: duplicateName ? 'home' : 'other',
                  names: 'fixture',
                ),
              ],
            ).toJson(),
          ),
          200,
        );
      }
      if (request.url.path == '/v1/rosters') {
        return Response(
          jsonEncode(
            Rosters(
              items: [
                Roster(
                  familyId: 'private',
                  name: 'home',
                  rosterVersion: rosterVersion,
                  founder: true,
                  canRename: true,
                  grantsName: false,
                  people: [],
                ),
              ],
            ).toJson(),
          ),
          200,
        );
      }
      Response fixture(Object value) =>
          Response.bytes(utf8.encode(jsonEncode(value)), 200);
      if (request.url.path == '/v1/calendar/read') {
        return fixture(
          Calendars(
            items: [
              CalendarHome(
                grants: [],
                selfRef: 'me',
                name: '虚构家',
                people: [],
                revision: 1,
                books: '',
                events: [
                  for (final who in ['me', 'other'])
                    VisibleAppointment(
                      key: 'private',
                      book: '',
                      title: '私密标题',
                      place: '精确位置',
                      start: 1,
                      end: 2,
                      day: false,
                      first: 0,
                      second: 0,
                      guests: [],
                      owner: who,
                      changed: 0,
                    ),
                ],
                slots: [],
                windows: [],
              ),
            ],
          ).toJson(),
        );
      }
      if (request.url.path == '/v1/expenses') {
        return fixture(
          ExpenseBooks(
            recipients: [],
            shares: [],
            received: [],
            books: [
              ExpenseBook(
                settlements: [],
                splits: [],
                relation: 'private',
                owner: 'me',
                name: '虚构甲',
                peer: '虚构乙',
                active: shared,
                entries: [
                  ExpenseInput(
                    label: '私人标签',
                    // 避免金额命中日志时间戳中的秒和小数部分。
                    cents: 8765,
                    relation: 'private',
                    operation: 'private',
                    author: 'me',
                    ownPaid: 8765,
                    peerPaid: 0,
                    beneficiary: '',
                    uses: [],
                  ),
                ],
                reviews: [],
                refunds: [],
              ),
            ],
          ).toJson(),
        );
      }
      if (request.url.path == '/v1/assignments') {
        return Response.bytes(
          utf8.encode(
            jsonEncode(
              TodoBoard(
                deleted: [],
                people: [],
                items: [
                  AssignedTodo(
                    revision: version,
                    requestId: 'private',
                    rotated: false,
                    hasNext: false,
                    history: [],
                    senderOperation: '',
                    recipientOperation: '',
                    senderMs: 0,
                    recipientMs: 0,
                    dueMs: 1,
                    todo: 'id',
                    title: '内部标题',
                    incoming: true,
                    name: '内部成员',
                    accepted: true,
                  ),
                ],
              ).toJson(),
            ),
          ),
          200,
        );
      }
      expect(request.url.path, '/v1/me/chat-eligibility');
      checks++;
      await authGate?.future;
      for (final value in [fake, model, question, 'Other/Chat']) {
        expect(request.headers.toString(), isNot(contains(value)));
      }
      expect(request.method, 'GET');
      expect(request.body, isEmpty);
      expect(request.url.query, isEmpty);
      expect(request.headers['Authorization'], 'Bearer fixture');
      if (offline) throw const ApiFailure('network');
      return Response(
        jsonEncode({'owner': currentOwner, 'eligible': eligible}),
        200,
      );
    });
    addTearDown(local.close);
    repo = IdentityRepository(
      ApiClient(Transport(local)),
      const FlutterSecureStorage(),
    );
    connection = ChatConnection(repo, owner, createClient);
    addTearDown(connection.close);
  });
  final fails = throwsA(isA<ChatIssue>());
  for (final tokens in [null, 3000, 1]) {
    test('核权中另一笔结算 $tokens，未知或超出预留须停止', () async {
      await configure();
      final a = MonthlyBudget(owner);
      await a.configure(model, 100, 0, 1000, 1000);
      final now = DateTime.now();
      await a.reserve('earlier', now, model, 20, 128);
      authGate = Completer<void>();
      final send = connection.send(model, question, automatic: true);
      final result = tokens == 1
          ? send.then<void>((_) {})
          : expectLater(send, fails);
      await Future<void>.delayed(Duration.zero);
      expect(await a.ledger.read(), hasLength(1));
      await a.settle(
        'earlier',
        now,
        true,
        tokens == null
            ? null
            : {'prompt_tokens': tokens, 'completion_tokens': 1},
      );
      authGate!.complete();
      await result;
      expect(requests, hasLength(tokens == 1 ? 1 : 0));
    });
  }
  test('跨连接并发预占，换价不重算，跨月和重复回执', () async {
    final a = MonthlyBudget(owner), b = MonthlyBudget(owner);
    final dec = DateTime(2026, 12, 31), jan = DateTime(2027, 1);
    await a.configure(model, 1, 0, 1000, 1000);
    final first = a.reserve('a', dec, model, 20, 800);
    final second = expectLater(
      b.reserve('b', dec, model, 20, 800),
      throwsA(isA<BudgetStop>()),
    );
    await first;
    await second;
    await b.configure(model, 1, 0, 2000, 2000);
    await b.reserve('c', jan, model, 20, 200);
    for (final n in [100, 200]) {
      await b.settle('a', dec, true, {
        'prompt_tokens': n,
        'completion_tokens': 3,
      });
    }
    expect((await a.read())['2026-12']['spent'], 103000);
    expect(MonthlyBudget.held((await a.read())['2027-01']), 568000);
    expect((await MonthlyBudget('other').read())['policy'], isNull);
    await ChatVault.eraseFor(owner);
    await a.settle('c', jan, true, null);
    expect(await a.read(), isEmpty);
  });
  test('重启遗留在途占额并阻止自动调用，核对后手动发送仍可用', () async {
    await configure();
    final a = MonthlyBudget(owner);
    await a.configure(model, 2, 0, 1000, 1000);
    final data = await a.read();
    final month = MonthlyBudget.month(DateTime.now());
    data[month]['pending']['interrupted'] = {
      'cost': 1000000,
      'i': 1000,
      'o': 1000,
    };
    await ChatVault.storage.write(key: a.key, value: jsonEncode(data));
    await a.ledger.clear();
    await expectLater(connection.send(model, question), fails);
    await a.configure(model, 3, 0, 1000, 1000);
    await expectLater(connection.send(model, question, automatic: true), fails);
    expect(requests, isEmpty);
    connection.confirmBudget = (notice) async => notice.contains('费用未知');
    await connection.send(model, question);
    expect(requests, hasLength(1));
    expect(MonthlyBudget.held((await a.read())[month]), 1000000);
  });
  test('历史未知与清除、达限后测试及普通发送零调用', () async {
    await configure();
    final a = MonthlyBudget(owner);
    await a.ledger.start('legacy', DateTime.now(), silicon, model, '问题', '确认');
    await a.ledger.clear();
    await a.configure(model, 10, 0, 1, 1);
    await expectLater(connection.send(model, question, automatic: true), fails);
    await a.configure(model, 10, 0, 1, 1, supplement: 10);
    await expectLater(configure(test: true), fails);
    await expectLater(connection.send(model, question), fails);
    expect(requests, isEmpty);
  });
  test('提醒后跨月、改价、退后台、取消均释放，后台须逐次确认', () async {
    await configure();
    final a = MonthlyBudget(owner);
    await a.configure(model, 100, 1, 1000, 1000);
    for (final action in ['month', 'rate', 'pause', 'cancel']) {
      connection.clock = () => DateTime(2026, 12);
      connection.foreground = () => true;
      connection.confirmBudget = (message) async {
        expect(message, contains('达到提醒'));
        if (action == 'month') connection.clock = () => DateTime(2027, 1);
        if (action == 'rate') await a.configure(model, 90, 1, 1100, 1100);
        if (action == 'pause') connection.foreground = () => false;
        return action != 'cancel';
      };
      await expectLater(connection.send(model, question), fails);
      expect(MonthlyBudget.held((await a.read())['2026-12']), 0);
    }
    connection.confirmBudget = null;
    await expectLater(
      connection.send(model, question, background: true),
      fails,
    );
    expect(requests, isEmpty);
    connection.confirmBudget = (notice) async => notice.contains('后台');
    await connection.send(model, question, background: true);
    expect(requests, hasLength(1));
  });
  test('超时保留预留，清明细及切换模型不重置', () async {
    await configure();
    final a = MonthlyBudget(owner);
    await a.configure(model, 2, 0, 1000, 1000);
    status = 408;
    await expectLater(connection.send(model, question), fails);
    await a.ledger.clear();
    status = 200;
    await expectLater(connection.send(model, question), fails);
    await expectLater(
      connection.configure('new/model', fake, adultConsent: true, test: true),
      fails,
    );
    expect(requests, hasLength(1));
    final b = (await a.read())[MonthlyBudget.month(DateTime.now())];
    expect(b['spent'], greaterThan(1000000));
    expect(MonthlyBudget.uncertain(b), isTrue);
  });

  test('连接测试、拒发、超时、错误和成功仅记实际调用，不保存输入、返回或凭据', () async {
    final ledger = UsageLedger(owner);
    await configure(test: true);
    await configure();
    eligible = false;
    await expectLater(connection.send(model, question), fails);
    eligible = true;
    for (status in [408, 401]) {
      await expectLater(connection.send(model, question), fails);
    }
    status = 200;
    await connection.send(model, question);
    final rows = await ledger.read();
    expect(rows.map((r) => r['state']), ['成功', '错误', '超时 · 费用待核对', '成功']);
    expect(rows.last['basis'], '本人测试连接');
    expect(rows.first['total'], isNull);
    for (final value in [fake, question, reply]) {
      expect(jsonEncode(rows), isNot(contains(value)));
    }
    expect(await UsageLedger('other').read(), isEmpty);
  });
  test('写前无法读账本则停止，核权中取消移除待发', () async {
    final ledger = UsageLedger(owner);
    await configure();
    await ChatVault.storage.write(key: ledger.key, value: 'invalid');
    await expectLater(connection.send(model, question), fails);
    await ChatVault.storage.delete(key: ledger.key);
    authGate = Completer<void>();
    final result = expectLater(connection.send(model, question), fails);
    await Future<void>.delayed(Duration.zero);
    expect((await ledger.read()).single['state'], '结果未知');
    connection.cancel();
    authGate!.complete();
    await result;
    expect(await ledger.read(), isEmpty);
    expect(requests, isEmpty);
  });
  test('跨月分页、并发回执去重、矛盾分量、清除后的迟到回执', () async {
    final ledger = UsageLedger(owner);
    final pages = await Future.wait([
      for (var i = 0; i < 12; i++)
        ledger.start(
          '$i',
          DateTime(2026, 12, 31, 23, i + 55),
          silicon,
          model,
          '本次问题',
          '本人点击发送',
        ),
    ]);
    expect(pages.last, 1);
    await Future.wait([
      for (var i = 0; i < 12; i++)
        for (final total in [9, 27])
          UsageLedger(owner).finish(pages[i], '$i', '成功', {
            'prompt_tokens': i,
            'total_tokens': total,
          }),
    ]);
    final rows = await UsageLedger(owner).read();
    expect(rows, hasLength(12));
    expect(rows.where((r) => r['time'].startsWith('2027-01')), hasLength(7));
    expect(rows.last['total'], 9);
    expect(rows.first['total'], isNull);
    expect(rows.first['input'], isNull);
    final page = await ledger.start(
      'late',
      DateTime.now(),
      silicon,
      model,
      '固定问候',
      '本人测试连接',
    );
    await ChatVault.eraseFor(owner);
    await ledger.finish(page, 'late', '成功', null);
    expect(await ledger.read(), isEmpty);
    expect(usageEstimate(100, 200, '1', '2'), '¥0.000500');
    expect(usageEstimate(null, 200, '1', '2'), '未知');
    expect(usageEstimate(10, 200, '', '2'), '未知');
  });
  test('待发送写入回调失败不调用模型，清理时正在核权的发送失效', () async {
    final ledger = UsageLedger(owner);
    await configure();
    final key = '${ledger.key}.0';
    void failWrite(String? _) => throw StateError('fixture');
    ChatVault.storage.registerListener(key: key, listener: failWrite);
    try {
      await expectLater(configure(test: true), fails);
    } finally {
      ChatVault.storage.unregisterListener(key: key, listener: failWrite);
    }
    expect(requests, isEmpty);
    await ledger.clear();
    authGate = Completer<void>();
    final response = expectLater(connection.send(model, question), fails);
    await Future<void>.delayed(Duration.zero);
    await ledger.clear();
    authGate!.complete();
    await response;
    expect(requests, isEmpty);
    expect(await ledger.read(), isEmpty);
  });
  testWidgets('本人按月核对，缺项不作零，试算和清除须确认', (t) async {
    final ledger = UsageLedger(owner);
    final now = DateTime.now();
    final last = DateTime(now.year, now.month - 1);
    for (final time in [last, now]) {
      final id = time.toIso8601String();
      final page = await ledger.start(
        id,
        time,
        silicon,
        model,
        '本次问题',
        '本人点击发送',
      );
      await ledger.finish(
        page,
        id,
        '成功',
        time == now ? {'prompt_tokens': 100, 'completion_tokens': 200} : null,
      );
    }
    await t.pumpWidget(
      MaterialApp(home: ChatUsage(connection, const ChatChoice(model, true))),
    );
    await t.pumpAndSettle();
    expect(find.text('调用 1 次 · Token 300'), findsOneWidget);
    await t.tap(find.text('按服务商单价试算'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).first, '1');
    await t.enterText(find.byType(TextField).last, '2');
    await t.pump();
    expect(find.text('费用估算 · ¥0.000500'), findsOneWidget);
    await t.tap(find.byType(DropdownButton<String>));
    await t.pumpAndSettle();
    await t.tap(find.text(last.toIso8601String().substring(0, 7)).last);
    await t.pumpAndSettle();
    expect(find.text('调用 1 次 · Token 未知'), findsOneWidget);
    await t.ensureVisible(find.text('清除本机全部用量记录'));
    await t.tap(find.text('清除本机全部用量记录'));
    await t.pumpAndSettle();
    expect(await ledger.read(), hasLength(2));
    await t.ensureVisible(find.text('确认清除'));
    await t.tap(find.text('确认清除'));
    await t.pumpAndSettle();
    expect(await ledger.read(), isEmpty);
  });
  testWidgets('本月无调用也能从历史月返回，切月取消清除确认', (t) async {
    final ledger = UsageLedger(owner);
    final now = DateTime.now();
    final last = DateTime(now.year, now.month - 1);
    final page = await ledger.start(
      'id',
      last,
      silicon,
      model,
      '本次问题',
      '本人点击发送',
    );
    await ledger.finish(page, 'id', '成功', null);
    await t.pumpWidget(MaterialApp(home: ChatUsage(connection, null)));
    await t.pumpAndSettle();
    for (final time in [last, now]) {
      await t.tap(find.byType(DropdownButton<String>));
      await t.pumpAndSettle();
      await t.tap(find.text(time.toIso8601String().substring(0, 7)).last);
      await t.pumpAndSettle();
      if (time == last) {
        await t.ensureVisible(find.text('清除本机全部用量记录'));
        await t.tap(find.text('清除本机全部用量记录'));
        await t.pumpAndSettle();
        expect(find.text('确认清除'), findsOneWidget);
        await t.ensureVisible(find.byType(DropdownButton<String>));
      }
    }
    expect(find.text('确认清除'), findsNothing);
    expect(find.text('该月暂无调用记录'), findsOneWidget);
    expect(await ledger.read(), hasLength(1));
  });
  test('日程不带他人、标题或位置，账本只发有效共同账本净额，切家或撤权停发', () async {
    await configure();
    Future<ChatReview> get(ChatSource source) async =>
        (await connection.preview(model, question, source)).single;
    final old = await get(ChatSource.schedule);
    rosterVersion++;
    await expectLater(connection.send(model, question, review: old), fails);
    connection = ChatConnection(repo, owner, createClient);
    addTearDown(connection.close);
    await connection.load();
    final revoked = await get(ChatSource.book);
    shared = false;
    await expectLater(connection.send(model, question, review: revoked), fails);
    expect(requests, isEmpty);
    shared = true;
    for (final entry in {
      ChatSource.schedule: '本人日程数：1',
      ChatSource.book: '家庭账本净支出合计：87.65 元',
    }.entries) {
      final review = await get(entry.key);
      await connection.send(model, question, review: review);
      expect(body(requests.last)['messages'], [
        {'role': 'user', 'content': '${entry.value}\n\n本次问题：\n$question'},
      ]);
    }
  });
  Future<void> whileChecking(
    void Function() change, {
    ChatReview? review,
  }) async {
    authGate = Completer<void>();
    final before = checks;
    final done = expectLater(
      connection.send(model, question, review: review),
      fails,
    );
    await Future<void>.delayed(Duration.zero);
    expect(checks, before + 1);
    change();
    authGate!.complete();
    await done;
    authGate = null;
  }

  test('核权等待时本人切家再切回，旧问题、旧引用、已确认内容均不发', () async {
    await configure();
    void roundTrip() {
      connection.switchHome('private');
      connection.switchHome(null);
    }

    await whileChecking(roundTrip);
    final book = (await connection.preview(
      model,
      question,
      ChatSource.book,
    )).single;
    await whileChecking(roundTrip, review: book);
    expect(requests, isEmpty);
    await connection.send(model, question);
    final reply = connection.lastReply!;
    final cite = (await connection.preview(
      model,
      question,
      ChatSource.quote,
      quote: reply,
    )).single;
    await whileChecking(roundTrip, review: cite);
    await expectLater(
      connection.preview(model, question, ChatSource.quote, quote: reply),
      fails,
    );
    expect(requests, hasLength(1));
  });
  test('核权等待中撤回共享或家庭版本改变，未调用模型', () async {
    await configure();
    final book = (await connection.preview(
      model,
      question,
      ChatSource.book,
    )).single;
    await whileChecking(() => shared = false, review: book);
    await whileChecking(() => rosterVersion++);
    expect(requests, isEmpty);
  });
  test('同名家庭即使只有一个有日程，按家筛选和本人预览都停发', () async {
    duplicateName = true;
    await configure();
    for (final id in [null, 'private']) {
      connection.switchHome(id);
      await expectLater(
        connection.preview(model, question, ChatSource.schedule),
        fails,
      );
    }
    expect(requests, isEmpty);
  });
  test('按家庭成员编号过滤日程，无法分家的汇总停发', () async {
    await configure();
    connection.switchHome('other');
    expect(
      await connection.preview(model, question, ChatSource.schedule),
      isEmpty,
    );
    for (final s in [ChatSource.book, ChatSource.todo]) {
      await expectLater(connection.preview(model, question, s), fails);
    }
    connection.switchHome('private');
    final selected = (await connection.preview(
      model,
      question,
      ChatSource.schedule,
    )).single;
    expect(selected.content, '本人日程数：1\n\n本次问题：\n$question');
    missingScope = true;
    await expectLater(
      connection.send(model, question, review: selected),
      fails,
    );
    await expectLater(connection.send(model, question), fails);
    expect(requests, isEmpty);
    expect((await connection.load())?.enabled, isFalse);
    await connection.erase();
  });
  test('同文回复分开核对，多次引用继承最初账本授权', () async {
    await configure();
    final book = (await connection.preview(
      model,
      question,
      ChatSource.book,
    )).single;
    await connection.send(model, question, review: book);
    final first = connection.lastReply!;
    Future<ChatReview> cite(ChatReply r) async => (await connection.preview(
      model,
      question,
      ChatSource.quote,
      quote: r,
    )).single;
    await connection.send(model, question, review: await cite(first));
    final second = connection.lastReply!;
    await connection.send(model, question);
    final plain = connection.lastReply!;
    expect(plain.text, first.text);
    final again = await cite(second);
    await whileChecking(() => shared = false, review: again);
    await expectLater(cite(first), fails);
    await expectLater(cite(second), fails);
    await cite(plain);
    expect(requests, hasLength(3));
  });
  test('已发出后撤权丢弃迟到结果，不重发', () async {
    await configure();
    final book = (await connection.preview(
      model,
      question,
      ChatSource.book,
    )).single;
    gate = Completer<void>();
    final done = expectLater(
      connection.send(model, question, review: book),
      fails,
    );
    await Future<void>.delayed(Duration.zero);
    expect(requests, hasLength(1));
    shared = false;
    gate!.complete();
    await done;
    expect(connection.lastReply, isNull);
    expect(requests, hasLength(1));
  });
  test('普通输入、附加与真实返回的引用统一筛查', () async {
    await configure();
    for (final value in [
      '只存本机',
      '我的娃在星光学校',
      '110101199901010012',
      '密码 abc',
      'api key xyz',
      '私人日记原文',
      '照片',
      '我的血糖',
      '31.2222 121.1111',
    ]) {
      await expectLater(connection.send(model, value), fails);
      await expectLater(
        connection.preview(model, value, ChatSource.preference),
        fails,
      );
      responseText = value;
      await connection.send(model, question);
      await expectLater(
        connection.preview(
          model,
          question,
          ChatSource.quote,
          quote: connection.lastReply,
        ),
        fails,
      );
    }
    expect(requests, hasLength(9));
  });
  test('允许一般知识问题，阻止个人健康、日记、儿童资料及凭据', () async {
    await configure();
    for (final text in [
      '什么是健康饮食？',
      '如何写日记？',
      '请问怎样培养儿童阅读习惯？',
      '健康饮食有什么好处？',
      '日记怎么写？',
    ]) {
      await connection.send(model, text);
    }
    for (final text in [
      '我的血压120',
      '请介绍儿童阅读习惯孩子叫小林',
      '如何写日记？\n今天去了公园',
      '健康饮食是什么？我刚住院',
      '请问宝宝体温38度怎么办？',
      '小孩叫小明',
      '日记：我的一天',
      '什么是健康饮食？我确诊了',
      '账号：abc',
      '密钥 abc',
      '仅本机记录',
    ]) {
      await expectLater(connection.send(model, text), fails);
    }
    expect(requests, hasLength(5));
  });
  test('同名换钥、修改原记录、改问题、撤权均阻断预览，确认只用一次', () async {
    await configure();
    Future<ChatReview> prepare() async =>
        (await connection.preview(model, question, ChatSource.todo)).single;
    final stale = await prepare();
    version++;
    await expectLater(connection.send(model, question, review: stale), fails);
    final changed = await prepare();
    await expectLater(connection.send(model, next, review: changed), fails);
    final denied = await prepare();
    eligible = false;
    await expectLater(connection.send(model, question, review: denied), fails);
    eligible = true;
    final old = await prepare();
    final other = ChatConnection(repo, owner, createClient);
    addTearDown(other.close);
    await other.configure(
      model,
      'sk-other-fake-123',
      adultConsent: true,
      test: false,
    );
    await expectLater(connection.send(model, question, review: old), fails);
    expect(requests, isEmpty);
    await connection.load();
    final review = await prepare();
    await connection.send(model, question, review: review);
    await expectLater(connection.send(model, question, review: review), fails);
    expect(body(requests.single)['messages'], [
      {'role': 'user', 'content': '已接受待办数：1\n\n本次问题：\n$question'},
    ]);
  });
  test('默认本机，保存不调用模型。只发送当次问题或选中的一条回复', () async {
    expect(silicon.recommended, model);
    expect(await connection.load(), isNull);
    await configure();
    expect(checks, 1);
    expect(requests, isEmpty);
    final reopened = ChatConnection(repo, owner, createClient);
    addTearDown(reopened.close);
    expect((await reopened.load())?.enabled, isTrue);
    expect(await reopened.send(model, question, parseTask: true), reply);
    final first = requests.single;
    expect(
      first.url.toString(),
      'https://api.siliconflow.cn/v1/chat/completions',
    );
    expect(first.method, 'POST');
    expect(first.followRedirects, isFalse);
    expect(first.headers['Authorization'], 'Bearer $fake');
    expect(body(first)['model'], model);
    final messages = body(first)['messages'] as List;
    expect(messages, hasLength(2));
    expect(messages.first['role'], 'system');
    expect(messages.first['content'], contains('create_todo'));
    expect(messages.last, {'role': 'user', 'content': question});
    for (final s in [owner, fake, 'fixture']) {
      expect(first.body, isNot(contains(s)));
    }
    await reopened.send(
      model,
      next,
      review: (await reopened.preview(
        model,
        next,
        ChatSource.quote,
        quote: reopened.lastReply,
      )).single,
    );
    expect(
      body(requests.last)['messages'].last['content'],
      '引用之前的回复：\n$reply\n\n本次问题：\n$next',
    );
    await reopened.send(model, '另外写一句');
    expect(body(requests.last)['messages'].last['content'], '另外写一句');
  });
  testWidgets('旧用量中的疑似密钥不在使用中心显示', (t) async {
    final ledger = UsageLedger(owner);
    await ledger.start(
      'old',
      DateTime.now(),
      silicon,
      'test/SK-private-fixture',
      '固定问候',
      '本人测试连接',
    );
    await t.pumpWidget(MaterialApp(home: ChatUsage(connection, null)));
    await t.pumpAndSettle();
    expect(find.textContaining('模型 ID 已隐藏'), findsOneWidget);
    expect(find.textContaining('SK-private-fixture'), findsNothing);
  });
  test('误粘密钥的模型路径不发送、不保存、不记账', () async {
    await configure();
    for (final id in [
      'SK-Example',
      'fixture/sK-private-fixture/chat',
      'demo/Sk-Secret',
    ]) {
      for (final test in [true, false]) {
        await expectLater(
          connection.configure(id, fake, adultConsent: true, test: test),
          fails,
        );
      }
    }
    expect(await UsageLedger(owner).read(), isEmpty);
    expect(requests, isEmpty);
    expect((await connection.load())?.model, model);
  });
  test('测试失败分类、脱敏并保留原配置，网关超时也不重试', () async {
    await configure();
    for (final outcome in {
      401: '无效',
      402: '余额不足',
      408: '超时',
      504: '超时',
      200: '未收到',
    }.entries) {
      status = outcome.key;
      responseText = 'echo SK-OTHER-fixture';
      await expectLater(
        connection.configure(
          'Other/Chat',
          'sk-new-fixture',
          adultConsent: true,
          test: true,
        ),
        throwsA(
          isA<ChatIssue>().having(
            (e) => e.message,
            '提示',
            allOf(
              contains(outcome.value),
              isNot(contains(fake)),
              isNot(contains(responseText)),
            ),
          ),
        ),
      );
    }
    expect(requests, hasLength(5));
    final rows = await UsageLedger(owner).read();
    expect(rows.where((r) => r['state'] == '超时 · 费用待核对'), hasLength(2));
    expect(jsonEncode(rows).toLowerCase(), isNot(contains('sk-')));
    responseText = reply;
    await connection.send(model, question);
    expect(requests.last.headers['Authorization'], 'Bearer $fake');
  });
  test('测试等待中换号丢弃迟到回复', () async {
    gate = Completer<void>();
    final pending = configure(test: true);
    await Future<void>.delayed(Duration.zero);
    expect(requests, hasLength(1));
    IdentityRepository.sessionRevision.value++;
    gate!.complete();
    await expectLater(pending, fails);
    expect(await UsageLedger('other').read(), isEmpty);
  });
  testWidgets('测试中禁止编辑，后台取消后不显示过期成功', (t) async {
    final saved = await connection.configure(
      'fixture/demo',
      fake,
      adultConsent: true,
    );
    await t.pumpWidget(
      MaterialApp(home: Scaffold(body: ChatSettings(connection, saved))),
    );
    final field = find.byType(TextField);
    await t.enterText(field, 'test/Sk-secret-fixture');
    await t.pump();
    expect(t.widget<TextField>(field).controller!.text, 'fixture/demo');
    expect(find.textContaining('不能包含密钥'), findsOneWidget);
    final consent = find.byType(Checkbox);
    await t.ensureVisible(consent);
    await t.tap(consent);
    await t.pumpAndSettle();
    gate = Completer<void>();
    final button = find.text('测试连接');
    await t.ensureVisible(button);
    await t.pumpAndSettle();
    await t.tap(button);
    await t.pump(const Duration(milliseconds: 300));
    expect(requests, hasLength(1));
    expect(t.widget<TextField>(field).enabled, isFalse);
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      t.binding.handleAppLifecycleStateChanged(state);
    }
    gate!.complete();
    await t.pumpAndSettle();
    expect(find.textContaining('连接成功'), findsNothing);
    expect(t.widget<Checkbox>(consent).value, isFalse);
    expect((await connection.load())?.model, 'fixture/demo');
  });
  test('聊天粘贴同文仍是普通请求，交班润色不能替换引用', () async {
    await configure();
    await connection.send(model, shiftPrompt);
    final ordinary = connection.lastReply;
    expect(ordinary, isNotNull);
    await connection.polishShift(model);
    expect(connection.lastReply, same(ordinary));
    expect((await UsageLedger(owner).read()).map((r) => r['basis']), [
      '本人逐次确认',
      '本人点击发送',
    ]);
  });
  testWidgets('拒绝模板不发，失败不重试，可单独再次授权', (t) async {
    final saved = await connection.configure(model, fake, adultConsent: true);
    await t.pumpWidget(
      MaterialApp(home: Scaffold(body: ChatSettings(connection, saved))),
    );
    Future<void> tap(String text) async {
      final f = find.text(text);
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    const label = '润色成人通用交班模板';
    await tap(label);
    expect(find.textContaining(shiftPrompt), findsOneWidget);
    await tap('不发送，手动交接');
    expect(requests, isEmpty);
    status = 500;
    await tap(label);
    await tap('仅授权本次润色');
    expect(find.textContaining('仍可在照护权限逐条手动交接'), findsOneWidget);
    expect(requests, hasLength(1));
    status = 200;
    await tap(label);
    await tap('仅授权本次润色');
    expect(find.textContaining(reply), findsOneWidget);
    expect(requests, hasLength(2));
  });
  test('成人交班只发固定模板，不带之前对话', () async {
    await configure();
    await connection.send(model, question);
    expect(await connection.polishShift(model), reply);
    final data = body(requests.last);
    expect(data['messages'], [
      {'role': 'user', 'content': shiftPrompt},
    ]);
    expect(requests.length, 2);
    await connection.disable();
    await expectLater(connection.polishShift(model), fails);
    expect(requests.length, 2);
  });
  test('测试连接只发固定样例，不保存或覆盖现有配置', () async {
    await configure(test: true);
    expect(await connection.load(), isNull);
    expect(body(requests.single)['messages'].single['content'], '请只回复“你好”。');
    await configure();
    await connection.configure(
      'Other/Chat',
      'sk-sample-another',
      adultConsent: true,
      test: true,
    );
    expect((await connection.load())?.model, model);
    await connection.send(model, question);
    expect(requests.last.headers['Authorization'], 'Bearer $fake');
  });
  test('不可切换到任意网址，升级后尊重之前停用的设置，删除后不可复用', () async {
    await configure();
    await expectLater(
      connection.configure('https://example.org', '', adultConsent: true),
      fails,
    );
    await connection.configure('Other/Chat', '', adultConsent: true);
    await expectLater(connection.send(model, question), fails);
    await connection.send('Other/Chat', question);
    expect(requests.single.headers['Authorization'], 'Bearer $fake');
    await ChatVault.storage.write(
      key: ChatVault.slot(owner, silicon),
      value: jsonEncode({
        'model': 'Other/Chat',
        'key': fake,
        'enabled': false,
        'adultConsent': true,
      }),
    );
    expect((await connection.load())?.enabled, isFalse);
    await expectLater(connection.send('Other/Chat', question), fails);
    await connection.erase();
    expect(await connection.load(), isNull);
    await expectLater(
      connection.configure(model, '', adultConsent: true),
      fails,
    );
    expect(requests, hasLength(1));
  });
  test('离线核权失败不覆盖原设置，不调用模型，可切回本机', () async {
    await configure();
    offline = true;
    await expectLater(
      connection.configure('Other/Chat', '', adultConsent: true),
      fails,
    );
    expect((await connection.load())?.model, model);
    await expectLater(connection.send(model, question), fails);
    await connection.disable();
    expect((await connection.load())?.enabled, isFalse);
    expect(requests, isEmpty);
  });
  test('儿童不可沿用旧成人授权，查看设置、测试和发送均无外部请求', () async {
    await configure();
    eligible = false;
    expect((await connection.load())?.enabled, isFalse);
    await expectLater(connection.send(model, question), fails);
    await expectLater(configure(test: true), fails);
    expect(requests, isEmpty);
  });
  test('拒绝未确认、关联儿童、身份不符和敏感粘贴内容', () async {
    await expectLater(
      connection.configure(model, fake, adultConsent: false, test: true),
      fails,
    );
    eligible = false;
    await expectLater(configure(test: true), fails);
    await expectLater(configure(), fails);
    eligible = true;
    await configure();
    for (final value in [
      fake,
      owner,
      '我的孩子叫小明',
      '密码是 abc',
      '地址 31.1234,120.1234',
    ]) {
      await expectLater(connection.send(model, value), fails);
      await expectLater(
        connection.preview(model, question, ChatSource.quote),
        fails,
      );
    }
    eligible = false;
    await expectLater(connection.send(model, question), fails);
    eligible = true;
    currentOwner = 'YY0000000002';
    await expectLater(connection.send(model, question), fails);
    await expectLater(
      ChatConnection(repo, currentOwner, createClient).load(),
      fails,
    );
    expect(requests, isEmpty);
  });
  test('附加请求超时提示可能计费，确认不可再次使用', () async {
    await configure();
    final review = (await connection.preview(
      model,
      question,
      ChatSource.preference,
    )).first;
    status = 408;
    await expectLater(
      connection.send(model, question, review: review),
      throwsA(
        isA<ChatIssue>().having((e) => e.message, '超时', contains('可能已计费')),
      ),
    );
    await expectLater(connection.send(model, question, review: review), fails);
    expect(requests, hasLength(1));
  });
  test('异常不重试、不转发服务端原文或自动切换', () async {
    await configure();
    for (final code in [302, 400, 401, 402, 403, 404, 429, 500]) {
      status = code;
      await expectLater(
        connection.send(model, question),
        throwsA(
          isA<ChatIssue>().having(
            (e) => e.message,
            '提示',
            isNot(contains(fake)),
          ),
        ),
      );
    }
    expect(requests, hasLength(8));
    expect((await connection.load())?.enabled, isTrue);
  });
  test('取消和切换账号时丢弃迟到的结果', () async {
    await configure();
    for (var i = 0; i < 2; i++) {
      gate = Completer<void>();
      final response = connection.send(model, question);
      await Future<void>.delayed(Duration.zero);
      expect(requests, hasLength(i + 1));
      if (i == 0) {
        connection.cancel();
      } else {
        IdentityRepository.sessionRevision.value++;
      }
      gate!.complete();
      await expectLater(response, fails);
    }
    await expectLater(connection.send(model, question), fails);
    expect(requests, hasLength(2));
  });
  for (final erase in [true, false]) {
    test('确认停用立即阻断跨连接待发，身份读取延迟 $erase', () async {
      await configure();
      final slow = _SlowOwner();
      final other = ChatConnection(slow, owner, createClient);
      addTearDown(other.close);
      final confirm = Completer<bool>();
      final ready = Completer<void>();
      connection.confirmBudget = (_) {
        ready.complete();
        return confirm.future;
      };
      final budget = MonthlyBudget(owner);
      await budget.configure(model, 100, 1, 1000, 1000);
      final rejected = expectLater(connection.send(model, question), fails);
      await ready.future;
      final stopped = erase ? other.erase() : other.disable();
      addTearDown(() {
        if (!slow.ready.isCompleted) slow.ready.complete(owner);
      });
      await rejected.timeout(const Duration(seconds: 2));
      expect(
        MonthlyBudget.held(
          (await budget.read())[MonthlyBudget.month(DateTime.now())],
        ),
        0,
      );
      confirm.complete(true);
      slow.ready.complete(owner);
      await stopped;
      connection.cancel();
      await expectLater(configure(), fails);
      expect(requests, isEmpty);
      expect((await connection.load())?.enabled, erase ? isNull : isFalse);
    });
  }
  for (final remove in [true, false]) {
    test('已核权即将发送时另一连接确认停用，慢读身份仍为零调用 $remove', () async {
      await configure();
      final slow = _SlowOwner();
      final peer = ChatConnection(slow, owner, createClient);
      addTearDown(peer.close);
      late Future<void> stop;
      connection.foreground = () {
        stop = remove ? peer.erase() : peer.disable();
        return true;
      };
      try {
        await expectLater(connection.send(model, question), fails);
        expect(requests, isEmpty);
        expect(await UsageLedger(owner).read(), isEmpty);
      } finally {
        slow.ready.complete(owner);
        await stop;
      }
    });
  }
  test('关闭后不能测试留存密钥，重新启用须本人保存', () async {
    await configure();
    await connection.disable();
    await connection.load();
    await expectLater(
      connection.configure(model, '', adultConsent: true, test: true),
      fails,
    );
    expect(requests, isEmpty);
    await connection.configure(model, '', adultConsent: true);
    await connection.send(model, question);
    expect(requests, hasLength(1));
  });
  test('停用写回报错须告知未持久化，重试删除可恢复', () async {
    await configure();
    final key = ChatVault.slot(owner, silicon);
    void failWrite(String? _) => throw StateError('fixture');
    ChatVault.storage.registerListener(key: key, listener: failWrite);
    try {
      await expectLater(
        connection.disable(),
        throwsA(
          isA<ChatIssue>().having((e) => e.message, '提示', contains('重启后')),
        ),
      );
      await expectLater(connection.send(model, question), fails);
    } finally {
      ChatVault.storage.unregisterListener(key: key, listener: failWrite);
    }
    await connection.erase();
    expect(await connection.load(), isNull);
    expect(requests, isEmpty);
  });
  test('清理晚于停用、早于停用或在停用失败后都可恢复', () async {
    await configure();
    final slow = _SlowOwner();
    final other = ChatConnection(slow, owner, createClient);
    addTearDown(other.close);
    final first = other.disable();
    final clear = ChatVault.eraseFor(owner);
    slow.ready.complete(owner);
    await Future.wait([first, clear]);
    expect(await connection.load(), isNull);
    await configure();
    final older = ChatVault.eraseFor(owner);
    final slow2 = _SlowOwner();
    final later = ChatConnection(slow2, owner, createClient);
    addTearDown(later.close);
    final stopped = later.disable();
    await older;
    await expectLater(connection.load(), fails);
    slow2.ready.complete(owner);
    await stopped;
    expect(await connection.load(), isNull);
    await configure();
    final key = ChatVault.slot(owner, silicon);
    await ChatVault.storage.write(key: key, value: 'broken');
    await expectLater(
      connection.disable(),
      throwsA(
        isA<ChatIssue>().having((e) => e.message, '提示', contains('未能保存')),
      ),
    );
    await expectLater(configure(), fails);
    await ChatVault.eraseFor(owner);
    expect(await connection.load(), isNull);
    await configure();
  });
  test('停用抢占写回，旧保存不得恢复启用', () async {
    await configure();
    final other = ChatConnection(repo, owner, createClient);
    addTearDown(other.close);
    final key = ChatVault.slot(owner, silicon);
    Future<void>? stop;
    void interrupt(String? v) {
      if (v != null) stop ??= other.disable();
    }

    ChatVault.storage.registerListener(key: key, listener: interrupt);
    addTearDown(
      () => ChatVault.storage.unregisterListener(key: key, listener: interrupt),
    );
    await expectLater(
      connection.configure(model, 'sk-new-fake-12345', adultConsent: true),
      fails,
    );
    await stop!;
    expect((await connection.load())!.enabled, isFalse);
  });
  for (final mode in ['test', 'plain', 'extra', 'quote']) {
    test('停用丢弃迟到回复并保留未知费用 $mode', () async {
      await configure();
      final other = ChatConnection(repo, owner, createClient);
      addTearDown(other.close);
      if (mode == 'quote') await connection.send(model, question);
      final review = mode == 'extra' || mode == 'quote'
          ? (await connection.preview(
              model,
              next,
              mode == 'extra' ? ChatSource.todo : ChatSource.quote,
              quote: connection.lastReply,
            )).single
          : null;
      gate = Completer<void>();
      final result = expectLater(
        mode == 'test'
            ? configure(test: true)
            : connection.send(model, next, review: review),
        fails,
      );
      await Future<void>.delayed(Duration.zero);
      expect(requests.length, mode == 'quote' ? 2 : 1);
      await other.disable();
      await result.timeout(const Duration(seconds: 2));
      gate!.complete();
      expect(connection.lastReply, isNull);
      expect(
        (await UsageLedger(
          owner,
        ).read()).any((e) => e['state'].toString().contains('未知')),
        isTrue,
      );
    });
  }
  test('另一连接在核权时删除，阻止旧发送、测试和保存', () async {
    final other = ChatConnection(repo, owner, createClient);
    addTearDown(other.close);
    for (final action in <Future<Object> Function()>[
      () => connection.send(model, question),
      () => configure(test: true),
      () => configure(),
      () => connection.configure(model, '', adultConsent: true),
    ]) {
      await connection.load();
      await configure();
      final before = checks;
      authGate = Completer<void>();
      final rejected = expectLater(action(), fails);
      await Future<void>.delayed(Duration.zero);
      expect(checks, before + 1);
      await other.erase().timeout(const Duration(seconds: 2));
      authGate!.complete();
      await rejected;
      expect(await other.load(), isNull);
      expect(requests, isEmpty);
    }
  });
  test('注销在写入回调中清理，各服务分区不复活，保留另一账号', () async {
    await configure();
    final key = ChatVault.slot(owner, silicon);
    final other = ChatVault.slot('YY0000000002', silicon);
    final fixture = ChatVault.slot(owner, ChatProvider.fixture);
    await ChatVault.storage.write(key: other, value: 'other');
    await ChatVault.storage.write(key: fixture, value: 'fixture');
    Future<void>? cleared;
    void clear(String? value) {
      if (value != null) cleared ??= ChatVault.eraseFor(owner);
    }

    ChatVault.storage.registerListener(key: key, listener: clear);
    addTearDown(
      () => ChatVault.storage.unregisterListener(key: key, listener: clear),
    );
    await expectLater(
      connection.configure(model, 'sk-replaced-fixture', adultConsent: true),
      fails,
    );
    await cleared!;
    expect(await connection.load(), isNull);
    expect(await ChatVault.storage.read(key: fixture), isNull);
    expect(await ChatVault.storage.read(key: other), 'other');
  });
  test('另一连接清除或注销后拒收已发请求回包', () async {
    final other = ChatConnection(repo, owner, createClient);
    addTearDown(other.close);
    for (final clear in [other.erase, () => ChatVault.eraseFor(owner)]) {
      await configure();
      gate = Completer<void>();
      final rejected = expectLater(connection.send(model, question), fails);
      await Future<void>.delayed(Duration.zero);
      expect(requests, isNotEmpty);
      await clear();
      gate!.complete();
      await rejected;
      expect(await connection.load(), isNull);
      requests.clear();
    }
    expect(await UsageLedger(owner).read(), isEmpty);
  });
  test('F10 隔离连接串联普通提问、账本、超时、换服务商、停用和预算', () async {
    await configure(test: true);
    expect(body(requests.single)['messages'].single['content'], '请只回复“你好”。');
    await configure();
    await connection.preview(model, question, ChatSource.book);
    connection.cancel();
    expect(requests, hasLength(1));
    await connection.send(model, question);
    expect(body(requests.last)['messages'], [
      {'role': 'user', 'content': question},
    ]);
    final review = (await connection.preview(
      model,
      question,
      ChatSource.book,
    )).single;
    await connection.send(model, question, review: review);
    expect(
      body(requests.last)['messages'].single['content'],
      '家庭账本净支出合计：87.65 元\n\n本次问题：\n$question',
    );
    status = 408;
    await expectLater(
      connection.send(model, question),
      throwsA(
        isA<ChatIssue>().having((e) => e.message, '超时', contains('可能已计费')),
      ),
    );
    expect(requests, hasLength(4));
    final rows = await UsageLedger(owner).read();
    expect(rows.first['total'], isNull);
    for (final secret in [question, reply, fake, '87.65']) {
      expect(jsonEncode(rows), isNot(contains(secret)));
    }
    status = 200;
    final other = ChatConnection.switched(
      connection,
      ChatProvider.fixture,
      createClient,
    );
    addTearDown(other.close);
    expect(await other.load(), isNull);
    await expectLater(other.send(model, question), fails);
    const newKey = 'sk-fixture-second';
    await expectLater(
      other.configure(model, newKey, adultConsent: false),
      fails,
    );
    await other.configure(model, newKey, adultConsent: true);
    gate = Completer<void>();
    final pending = expectLater(other.send(model, question), fails);
    await Future<void>.delayed(Duration.zero);
    expect(requests, hasLength(5));
    expect(requests.last.headers['Authorization'], 'Bearer $newKey');
    await other.disable();
    gate!.complete();
    await pending;
    expect(other.lastReply, isNull);
    final budget = MonthlyBudget(owner);
    await budget.configure(model, 10, 0, 1, 1, supplement: 10);
    final back = ChatConnection.switched(other, silicon, createClient);
    addTearDown(back.close);
    await back.configure(model, fake, adultConsent: true);
    await expectLater(back.send(model, question), fails);
    expect(requests, hasLength(5));
  });
  test('切换服务商即使目标已有配置也须重填和重新同意', () async {
    await configure();
    var active = connection;
    for (final target in [
      ChatProvider.fixture,
      silicon,
      ChatProvider.fixture,
    ]) {
      final old = active;
      active = ChatConnection.switched(old, target, createClient);
      addTearDown(active.close);
      await expectLater(old.send(model, question), fails);
      expect(await active.load(), isNull);
      await expectLater(active.send(model, question), fails);
      await expectLater(active.configure(model, '', adultConsent: true), fails);
      final key = 'sk-fixture-${target.name}-${requests.length}';
      await expectLater(
        active.configure(model, key, adultConsent: false),
        fails,
      );
      await active.configure(model, key, adultConsent: true);
      await active.send(model, question);
      expect(requests.last.url, target.endpoint);
      expect(requests.last.headers['Authorization'] == 'Bearer $key', isTrue);
      expect(utf8.decode(requests.last.bodyBytes).contains(key), isFalse);
    }
    expect(requests, hasLength(3));
  });
  testWidgets('本机模拟不读密钥，离线、资源不足、异常、取消和换号均不转外发', (t) async {
    const adapter = MethodChannel('fixture/local');
    final pending = Completer<String>();
    var ready = true, generated = 0;
    offline = true;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(adapter, (
      call,
    ) async {
      if (call.method == 'available') return ready;
      expect(call.method, 'reply');
      generated++;
      if (generated == 1) return '离线草稿';
      if (generated == 2) throw PlatformException(code: 'resources');
      return pending.future;
    });
    // Even resolving the external credential slot would block the whole test.
    final lock = Completer<void>();
    final barrier = ChatVault.access(ChatVault.slot(owner, silicon))
        .serial(() => lock.future);
    try {
      await t.pumpWidget(
        ProviderScope(
          overrides: [
            identityProvider.overrideWithValue(repo),
            chatClientFactory.overrideWithValue(createClient),
            localDraftProvider.overrideWithValue(adapter),
          ],
          child: const MaterialApp(home: Scaffold(body: AssistantButton())),
        ),
      );
      await t.tap(find.text('我的助手'));
      await t.pumpAndSettle();
      Future<void> send() async {
        await t.enterText(find.byType(TextField), '你好');
        await t.tap(find.byTooltip('发送'));
        await t.pumpAndSettle();
      }

      await send();
      expect(
        find.byWidgetPredicate((w) => w is SelectableText && w.data == '离线草稿'),
        findsOneWidget,
      );
      ready = false;
      await send();
      expect(generated, 1);
      ready = true;
      await send();
      expect(
        find.byWidgetPredicate(
          (w) => w is SelectableText && w.data == '我在，今天过得怎么样？',
        ),
        findsNWidgets(2),
      );
      await send();
      await t.tap(find.byTooltip('停止'));
      await t.pumpAndSettle();
      await send();
      IdentityRepository.sessionRevision.value++;
      pending.complete('迟到的本机草稿');
      await t.pumpAndSettle();
    } finally {
      lock.complete();
      await barrier;
    }
    expect(generated, 4);
    expect(
      find.byWidgetPredicate((w) => w is SelectableText && w.data == '迟到的本机草稿'),
      findsNothing,
    );
    expect(requests, isEmpty);
    expect(checks, 0);
  });
  testWidgets('旧设置页在另一连接停用后不能重新启用或测试', (t) async {
    final saved = await configure();
    final peer = ChatConnection(repo, owner, createClient);
    addTearDown(peer.close);
    await t.pumpWidget(
      MaterialApp(home: Scaffold(body: ChatSettings(connection, saved))),
    );
    await peer.disable();
    await connection.load();
    expect(find.text('保存并使用'), findsNothing);
    Future<void> tap(Finder button) async {
      await t.ensureVisible(button);
      await t.pumpAndSettle();
      await t.tap(button);
      await t.pumpAndSettle();
    }

    await tap(find.text('测试连接'));
    expect(find.textContaining('设置已变化'), findsOneWidget);
    await tap(find.text('更换密钥'));
    await t.enterText(find.byType(TextField).last, fake);
    await tap(find.byType(Checkbox));
    await tap(find.text('保存并使用'));
    expect(find.textContaining('设置已变化'), findsOneWidget);
    expect((await peer.load())!.enabled, isFalse);
    expect(requests, isEmpty);
  });
  testWidgets('旧设置换模型和编辑 ID 需重新确认，后台与换号清除草稿', (t) async {
    final old = await configure();
    await t.pumpWidget(
      MaterialApp(home: Scaffold(body: ChatSettings(connection, old))),
    );
    Future<void> tap(String text) async {
      final f = find.text(text);
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    bool agreed() => t.widget<Checkbox>(find.byType(Checkbox)).value!;
    expect(find.byType(Checkbox), findsNothing);
    expect(find.textContaining('每次输入'), findsOneWidget);
    await tap('自定义对话模型 · 硅基流动');
    expect(agreed(), isFalse);
    await t.ensureVisible(find.byType(Checkbox));
    await t.tap(find.byType(Checkbox));
    await t.pumpAndSettle();
    expect(agreed(), isTrue);
    await t.enterText(find.byType(TextField), 'Other/Chat');
    await t.pump();
    expect(agreed(), isFalse);
    await tap('更换密钥');
    final field = find.byType(TextField).last;
    final controller = t.widget<TextField>(field).controller!;
    await t.enterText(field, fake);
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
    expect(controller.text, isEmpty);
    expect((await connection.load())?.model, model);
    await tap('更换密钥');
    await t.enterText(field, fake);
    IdentityRepository.sessionRevision.value++;
    await t.pumpAndSettle();
    expect(controller.text, isEmpty);
    expect(find.text('账号已切换，请返回。'), findsOneWidget);
    expect(requests, isEmpty);
  });
  for (final quote in [false, true]) {
    testWidgets('核对弹窗可直接停用或清钥，旧确认不能继续 $quote', (t) async {
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await configure();
      await t.pumpWidget(
        ProviderScope(
          overrides: [
            identityProvider.overrideWithValue(repo),
            chatClientFactory.overrideWithValue(createClient),
          ],
          child: const MaterialApp(home: Scaffold(body: AssistantButton())),
        ),
      );
      Future<void> tap(Finder f) async {
        await t.ensureVisible(f.last);
        await t.pumpAndSettle();
        await t.tap(f.last);
        await t.pumpAndSettle();
      }

      await tap(find.text('我的助手'));
      if (quote) {
        await t.enterText(find.byType(TextField), question);
        await tap(find.byTooltip('发送'));
        await tap(find.text('引用回复'));
        await t.enterText(find.byType(TextField), next);
        await tap(find.byTooltip('发送'));
      } else {
        await t.enterText(find.byType(TextField), question);
        await tap(find.byTooltip('附加内容'));
        await tap(find.text('本次偏好'));
        await tap(find.text('本次偏好 · 简短回答'));
      }
      expect(find.text('确认发送'), findsOneWidget);
      if (quote) {
        await tap(find.text('清除密钥'));
        await tap(find.text('确认删除'));
      } else {
        await tap(find.text('关闭外部 AI'));
      }
      expect(find.text('确认发送'), findsNothing);
      expect(find.text('选择模型'), findsOneWidget);
      expect((await connection.load())?.enabled, quote ? isNull : isFalse);
      expect(requests, hasLength(quote ? 1 : 0));
    });
  }
  testWidgets('从助手顶部设置，取消引用不调用，确认仅附选中回复，移除密钥回到本机', (t) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    t.view.physicalSize = const Size(430, 930);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          identityProvider.overrideWithValue(repo),
          chatClientFactory.overrideWithValue(createClient),
        ],
        child: const MaterialApp(home: Scaffold(body: AssistantButton())),
      ),
    );
    Future<void> tap(Finder f) async {
      await t.ensureVisible(f.last);
      await t.pumpAndSettle();
      await t.tap(f.last);
      await t.pumpAndSettle();
    }

    await tap(find.text('我的助手'));
    await tap(find.text('选择模型'));
    final keyField = find.byType(TextField).last;
    expect(t.widget<TextField>(keyField).obscureText, isTrue);
    await t.enterText(keyField, fake);
    await tap(find.byType(CloseButton));
    await tap(find.text('选择模型'));
    expect(t.widget<TextField>(keyField).controller!.text, isEmpty);
    expect(checks, 0);
    expect(requests, isEmpty);
    await t.enterText(keyField, fake);
    await tap(find.byType(Checkbox));
    await tap(find.text('测试连接'));
    expect(find.textContaining('连接成功'), findsOneWidget);
    expect(await connection.load(), isNull);
    await tap(find.text('保存并使用'));
    expect(find.text('DeepSeek-V4.1-Flash'), findsOneWidget);
    await t.enterText(find.byType(TextField), question);
    await tap(find.byTooltip('发送'));
    await t.enterText(find.byType(TextField), next);
    await tap(find.byTooltip('附加内容'));
    await tap(find.text('本次偏好'));
    expect(find.text('本次偏好 · 简短回答'), findsOneWidget);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(find.text('本次偏好 · 简短回答'), findsNothing);
    expect(requests, hasLength(2));
    await tap(find.text('引用回复'));
    await t.enterText(find.byType(TextField), next);
    await tap(find.byTooltip('发送'));
    await tap(find.text('取消'));
    expect(requests, hasLength(2));
    await tap(find.byTooltip('发送'));
    await tap(find.text('确认发送'));
    expect(requests, hasLength(3));
    expect(body(requests.last)['messages'].last['content'], contains(reply));
    expect(
      body(requests.last)['messages'].last['content'],
      isNot(contains(question)),
    );
    await tap(find.text('DeepSeek-V4.1-Flash'));
    expect(find.text('保存并使用'), findsNothing);
    await tap(find.text('更换密钥'));
    expect(find.text('保存并使用'), findsOneWidget);
    await tap(find.text('取消更换'));
    expect(find.text('保存并使用'), findsNothing);
    await tap(find.text('自定义对话模型 · 硅基流动'));
    expect(find.text('切换并使用此模型'), findsOneWidget);
    await tap(find.text('DeepSeek-V4.1-Flash · 硅基流动'));
    expect(find.text('切换并使用此模型'), findsNothing);
    expect(find.text('停用在线对话'), findsNothing);
    expect(find.text('改用本机模式'), findsNothing);
    expect((await connection.load())?.enabled, isTrue);
    expect(requests, hasLength(3));
    await tap(find.text('删除本机密钥'));
    await tap(find.text('确认删除'));
    expect(find.text('选择模型'), findsOneWidget);
    expect(await connection.load(), isNull);
  });

  testWidgets('已启用的模型处理待办和改期，草稿不随追问外发，未确认可放弃', (t) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await configure();
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          identityProvider.overrideWithValue(repo),
          chatClientFactory.overrideWithValue(createClient),
        ],
        child: const MaterialApp(home: Scaffold(body: AssistantButton())),
      ),
    );
    Future<void> tap(Finder f) async {
      await t.ensureVisible(f.last);
      await t.pumpAndSettle();
      await t.tap(f.last);
      await t.pumpAndSettle();
    }

    await tap(find.text('我的助手'));
    Future<void> ask(String input, String result) async {
      responseText = result;
      await t.enterText(find.byType(TextField), input);
      await tap(find.byTooltip('发送'));
    }

    await ask(
      '提醒我明早八点去取快递',
      '{"action":"create_todo","title":"取快递","date":"明天","time":"08:00","remind":true}',
    );
    expect(requests, hasLength(1));
    expect(find.text('取快递'), findsOneWidget);
    expect(find.textContaining('08:00'), findsOneWidget);
    expect(find.text('已加入个人待办'), findsNothing);
    await ask('还是晚一个半小时吧', '{"action":"update_todo","shiftMinutes":90}');
    expect(requests, hasLength(2));
    expect(body(requests.last)['messages'].last['content'], '还是晚一个半小时吧');
    expect(jsonEncode(body(requests.last)), isNot(contains('取快递')));
    expect(find.textContaining('09:30'), findsOneWidget);
    expect(find.text('取快递'), findsOneWidget);
    await ask('改到晚上', '{"action":"update_todo","time":"27:30"}');
    expect(find.textContaining('09:30'), findsOneWidget);
    expect(find.textContaining('27:30'), findsNothing);
    await ask('改到六点', '已为你设置好明早六点的提醒。');
    expect(find.textContaining('已为你设置好'), findsNothing);
    expect(find.textContaining('没有保存'), findsOneWidget);
    expect(find.textContaining('09:30'), findsOneWidget);
    await tap(find.byTooltip('放弃草稿'));
    expect(find.text('已加入个人待办'), findsNothing);
    expect(find.text('取快递'), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets(
    '个人提醒被拒绝仍保留已保存事项，防止连点和重复提交',
    (t) async {
      final dir = Directory.systemTemp.createTempSync();
      final messenger = t.binding.defaultBinaryMessenger;
      const epoch = MethodChannel('yangyang/epoch');
      messenger.setMockMethodCallHandler(epoch, (_) async => dir.path);
      var permissionPrompts = 0;
      messenger.setMockMethodCallHandler(alerts, (call) async {
        if (call.method == 'request') permissionPrompts++;
        return false;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(epoch, null);
        messenger.setMockMethodCallHandler(alerts, null);
        dir.deleteSync(recursive: true);
      });
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await configure();
      // This test uses the local DB without an account service.
      await t.pumpWidget(
        ProviderScope(
          overrides: [
            identityProvider.overrideWithValue(repo),
            chatClientFactory.overrideWithValue(createClient),
          ],
          child: const MaterialApp(home: Scaffold(body: AssistantButton())),
        ),
      );
      await t.tap(find.text('我的助手'));
      await t.pumpAndSettle();
      responseText = '{"action":"create_todo","title":"取包裹","afterMinutes":30,"remind":true}';
      await t.enterText(find.byType(TextField), '过半小时提醒我取包裹');
      await t.tap(find.byTooltip('发送'));
      await t.pumpAndSettle();
      expect(permissionPrompts, 0);
      expect(await todoRows(owner), isEmpty);
      final submit = find.text('添加并提醒');
      await t.ensureVisible(submit);
      await t.pumpAndSettle();
      await t.tap(submit);
      await t.tap(submit);
      await t.pumpAndSettle();
      expect(permissionPrompts, 1);
      expect(find.text(todoPermissionIssue), findsOneWidget);
      expect(find.text('打开通知设置'), findsOneWidget);
      expect(find.text('个人待办草稿'), findsNothing);
      expect((await todoRows(owner)).single.title, '取包裹');
      expect(requests, hasLength(1));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    skip: serverRecordsEnabled,
  );
}

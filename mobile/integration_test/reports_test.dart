import 'package:flutter/services.dart' show MethodChannel;
import 'package:yangyang/features/diary_store.dart' show clipChannel;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/expenses.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/features/ledger.dart';

import 'accounts.dart';

class _Link extends Transport {
  bool offline = false;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) {
    if (offline) throw const ApiFailure('network');
    return super.send(method, path, body: body, token: token);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('登记家庭消费 · 消费报表与冷启', (t) async {
    await Future<void>.delayed(const Duration(seconds: 2));
    expect(Uri.parse(Transport.origin).port, 18335);
    const cold = bool.fromEnvironment('READ_BACK');
    final link = _Link();
    addTearDown(link.close);
    const storage = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final repo = IdentityRepository(ApiClient(link), storage);
    final phone = Platform.isAndroid ? '13900033551' : '13900033552';
    if (!cold) {
      await testAccount(repo, phone, '禾');
    }
    final owner = (await repo.diaryOwner())!;
    final scope = IdentityRepository.sessionKey.replaceFirst(
      RegExp(r'\.session$'),
      '',
    );
    final key = '$scope.ledger.v1.$owner';
    final journal = '$key.pending';
    link.offline = cold;
    Future<void> hit(String s) async {
      final matches = find.text(s);
      for (int i = 0; i < 100 && matches.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(matches, findsWidgets);
      final f = matches.last;
      await Scrollable.ensureVisible(t.element(f), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    Future<void> open(String who) async {
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: Expenses(key: ValueKey(who), repo: repo, owner: who),
            ),
          ),
        ),
      );
      await hit('登记家庭消费');
      await hit('多账本与账户');
      for (int i = 0; i < 100 && find.text('家庭合计').evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
    }

    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    Future<void> fill(String name, String v) async {
      final f = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == name,
      );
      await t.ensureVisible(f);
      await t.enterText(f, v);
      await t.pumpAndSettle();
    }

    final other = Platform.isAndroid ? '13900033553' : '13900033554';
    if (!cold) {
      for (final x in [
        Posting(
          'a',
          '本',
          '甲',
          '支出',
          100,
          20251231,
          ['=1', '旅行', '商,"店', '', '餐饮'],
          '',
          private: false,
        ),
        Posting(
          'b',
          '本',
          '甲',
          '支出',
          300,
          20260101,
          ['', '旅行', '', '', '交通'],
          '',
          private: false,
        ),
        Posting(
          'c',
          '本',
          '乙',
          '收入',
          500,
          20260101,
          ['', '', '', ''],
          '',
          private: false,
        ),
        Posting(
          't',
          '本',
          '甲',
          '转账',
          50,
          20260102,
          ['乙', '', '', ''],
          '乙',
          private: false,
        ),
      ]) {
        await repo.ledger(owner, x);
      }
    }
    void verifyLinks() {
      Posting row(
        String id,
        int day, [
        String kind = '支出',
        String a = '甲',
        String to = '',
      ]) => Posting(id, '本', a, kind, 100, day, ['=1', '私密', '', ''], to);
      final l = Ledger()
        ..post(row('i', 20251201, '收入'))
        ..post(row('a', 20251202));
      void order(String op, int n, [String name = '餐', String link = '']) =>
          l.post(l.order(op, op, '本', '甲', 20251201, n, 1, name, link));
      order('分配', 80);
      order('月预算', 200);
      order('结转', 1);
      for (final n in [0, 79]) {
        expect(
          () => l.preview('d', '本', '甲', '本人', '更正', {'a': 0, 'i': n}),
          throwsStateError,
        );
      }
      l.post(l.preview('x', '本', '甲', '本人', '更正', {'a': 50}).order);
      expect(Ledger(l.encode()).incoming(('本', '甲', 202601)), 150);
      order('周期支出', 50);
      order('关联', 0, '周期支出/0', 'a');
      l.post(row('b', 20251203));
      l.post(
        Posting('p', '本', '甲', '垫付', 0, 20251203, [
          '票',
          'CNY',
          '1',
          '1',
          '甲:1',
          '食:1',
          '乙:1',
        ], 'b'),
      );
      for (final id in ['a', 'b']) {
        expect(
          () => Ledger(l.encode()).preview('d', '本', '甲', '本人', '改', {id: 0}),
          throwsStateError,
        );
      }
    }

    verifyLinks();
    if (cold) {
      final before = Ledger((await storage.read(key: key))!);
      expect(before.balance('本', '甲'), -350);
      expect(before.history('本', '甲'), hasLength(Platform.isAndroid ? 5 : 3));
      final pending = Posting.read(
        jsonDecode((await storage.read(key: journal))!),
      );
      expect(pending.id, 'pending-only');
      final recovered = await repo.ledger(owner);
      expect(await storage.read(key: journal), isNull);
      expect(await storage.read(key: key), recovered.encode());
      expect((await repo.ledger(owner, pending)).encode(), recovered.encode());
      expect(recovered.balance('本', '甲'), -300);
      expect(
        recovered.history('本', '甲'),
        hasLength(Platform.isAndroid ? 6 : 4),
      );
    }
    await open(owner);

    await hit(cold ? '家庭 · 甲 ¥-3.00' : '家庭 · 甲 ¥-4.50');
    Future<void> show() async {
      await hit('消费报表与纠错');
      await fill('起日 YYYYMMDD', '20251231');
      await fill('止日 YYYYMMDD', '20260102');
      await hit('查看报表');
    }

    await show();
    if (!cold) {
      await hit('餐饮 · 25.0%');
      expect(find.textContaining('餐饮 · a'), findsOneWidget);
      expect(find.textContaining('交通 · b'), findsNothing);
      await hit('交通 · 75.0%');
      expect(find.textContaining('交通 · b'), findsOneWidget);
      await hit('收支结余 ¥-4.00');
      await hit('202512 收入 ¥0.00 · 支出 ¥1.00');
      await hit('已结束的零开销日 1 天');
      await hit('20260102');
      expect(find.text('20260102 转账 · 只读'), findsOneWidget);
      await hit('导出本账户区间 CSV');
      await t.pump(const Duration(seconds: 1));
      await t.pumpAndSettle();
      final csv = t
          .widget<SelectableText>(find.byType(SelectableText).last)
          .data!;
      expect(csv, contains("'=1"));
      expect(csv, contains('商,""店'));
      expect(csv, isNot(contains('乙')));
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final saved = File(
        '${Directory.systemTemp.path}/r335-${DateTime.now().microsecondsSinceEpoch}.csv',
      );
      var pick = false;
      messenger.setMockMethodCallHandler(clipChannel, (call) async {
        switch (call.method) {
          case 'pickStories':
            return pick;
          case 'writeStory':
            await saved.writeAsBytes(
              call.arguments['bytes'] as List<int>,
              flush: true,
            );
            return null;
          case 'finishStories':
            expect(call.arguments, true);
            return null;
          default:
            throw StateError(call.method);
        }
      });
      addTearDown(() async {
        messenger.setMockMethodCallHandler(clipChannel, null);
        if (await saved.exists()) await saved.delete();
      });
      await hit('选择文件夹保存 CSV');
      await t.pump(const Duration(seconds: 1));
      await t.pumpAndSettle();
      expect(await saved.exists(), false);
      pick = true;
      await hit('选择文件夹保存 CSV');
      await t.pump(const Duration(seconds: 1));
      await t.pumpAndSettle();
      expect(await saved.readAsBytes(), utf8.encode(csv));
      messenger.setMockMethodCallHandler(clipChannel, null);
      final l = await repo.ledger(owner);
      await fill('20251231 支出 ¥1.00 · a', '0');
      await fill('20260101 支出 ¥3.00 · b', '4');
      await fill('纠错原因', '改票');
      await hit('预览差额');
      expect(find.text('202512 结余变化 ¥1.00'), findsOneWidget);
      expect(find.text('202601 结余变化 ¥-1.00'), findsOneWidget);
      await hit('取消预览');
      expect((await repo.ledger(owner)).encode(), l.encode());
      await hit('预览差额');
      await hit('确认纠错');
      await t.pump(const Duration(seconds: 1));
      await t.pumpAndSettle();
      await show();
      await hit('恢复 20251231 支出 ¥1.00 · a');
      await fill('纠错原因', '恢复');
      await hit('预览差额');
      await hit('确认纠错');
      await t.pump(const Duration(seconds: 1));
      await t.pumpAndSettle();
      final next = await repo.ledger(owner);
      expect(next.balance('本', '甲'), -550);
      final op = next.preview('retry', '本', '甲', owner, '核对', {'b': 200}).order;
      await Future.wait([repo.ledger(owner, op), repo.ledger(owner, op)]);
      final after = await repo.ledger(owner);
      expect(after.balance('本', '甲'), -350);
      expect(after.history('本', '甲'), hasLength(3));
      expect(Ledger(after.encode()).balance('本', '甲'), -350);
      await expectLater(
        repo.ledger(
          owner,
          l.preview('old', '本', '甲', owner, '旧', {'a': 0}).order,
        ),
        throwsStateError,
      );
      await t.pumpWidget(const SizedBox.shrink());
      await open(owner);
      await hit('家庭 · 甲 ¥-3.50');
      await show();
      await hit('导出本账户区间 CSV');
      await t.pump(const Duration(seconds: 1));
      await t.pumpAndSettle();
      final events = <String>[];
      messenger.setMockMethodCallHandler(clipChannel, (call) async {
        events.add(call.method);
        if (call.method == 'pickStories') {
          t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
          await repo.ledger(
            owner,
            Posting('later', '本', '私人', '收入', 10, 20260101, [
              '',
              '',
              '',
              '',
            ], ''),
          );
          t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          return true;
        }
        if (call.method == 'finishStories') {
          expect(call.arguments, false);
        }
        return null;
      });
      await hit('选择文件夹保存 CSV');
      for (var i = 0; i < 100 && events.length < 2; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(events, ['pickStories', 'finishStories']);
      messenger.setMockMethodCallHandler(clipChannel, null);
      await t.pumpWidget(const SizedBox.shrink());
      // Simulate losing the receipt after the ledger replacement.
      const channel = MethodChannel('yangyang/plan-storage');
      Future<void> flush() async {
        if (Platform.isAndroid) {
          expect(await channel.invokeMethod<bool>('flush'), true);
        }
      }

      await storage.write(key: journal, value: jsonEncode(op));
      await flush();
      expect(await storage.read(key: journal), jsonEncode(op));
      final replay = await repo.ledger(owner);
      expect(replay.history('本', '甲'), hasLength(3));
      expect(await storage.read(key: journal), isNull);
      // The next operation has never been posted. Leave only its journal.
      if (Platform.isAndroid) {
        final fault = replay.preview('barrier', '本', '甲', owner, '失败注入', {
          'a': 110,
        }).order;
        messenger.setMockMethodCallHandler(channel, (call) async => false);
        try {
          await expectLater(repo.ledger(owner, fault), throwsException);
        } finally {
          messenger.setMockMethodCallHandler(channel, null);
        }
        expect(await storage.read(key: journal), jsonEncode(fault));
        expect(await storage.read(key: key), replay.encode());
        final restored = await repo.ledger(owner, fault);
        expect(restored.balance('本', '甲'), -360);
        expect(await storage.read(key: journal), isNull);
        await repo.ledger(
          owner,
          restored.preview('undo', '本', '甲', owner, '复核', {'a': 100}).order,
        );
      }
      final base = await repo.ledger(owner);
      final only = base.preview('pending-only', '本', '甲', owner, '待写', {
        'b': 150,
      }).order;
      await storage.write(key: journal, value: jsonEncode(only));
      await flush();
      expect(await storage.read(key: key), base.encode());
      expect(await storage.read(key: journal), jsonEncode(only));
    } else {
      expect(find.text('收支结余 ¥-2.50'), findsOneWidget);
      await hit('导出本账户区间 CSV');
      await t.pump(const Duration(seconds: 1));
      await t.pumpAndSettle();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <String>[];
      messenger.setMockMethodCallHandler(clipChannel, (call) async {
        if (call.method.startsWith('clear')) return null;
        calls.add(call.method);
        if (call.method == 'pickStories') {
          link.offline = false;
          await testAccount(repo, other, '远');
          return true;
        }
        if (call.method == 'finishStories') {
          expect(call.arguments, false);
        }
        return null;
      });
      await hit('选择文件夹保存 CSV');
      for (var i = 0; i < 100 && calls.length < 2; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(calls, ['pickStories', 'finishStories']);
      messenger.setMockMethodCallHandler(clipChannel, null);
      await t.pumpWidget(const SizedBox.shrink());
      link.offline = true;
      await open((await repo.diaryOwner())!);

      expect(find.textContaining('家庭 · 甲'), findsNothing);
    }
  });
}

import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';
import 'package:yangyang/features/card_opening.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Network extends Transport {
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
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('卡包与冷启', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = _Network();
    addTearDown(link.close);
    const n = int.fromEnvironment('CARD_OWNER');
    expect([8611, 8621], contains(n));
    expect(Uri.parse(Transport.origin).host, '127.0.0.1');
    final api = ApiClient(link);
    final repo = IdentityRepository(api, vault);
    Future<SignIn> login(int number) async {
      final d = await link.send('GET', '/fixture/$number');
      return SignIn.fromJson(d);
    }

    Future<void> see(String text) async {
      for (
        int i = 0;
        i < 120 && find.textContaining(text).evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.textContaining(text), findsWidgets, reason: text);
    }

    Future<void> hit(String text) async {
      await see(text);
      final f = find.textContaining(text).last;
      await Scrollable.ensureVisible(t.element(f), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    Future<void> open([SignIn? user]) async {
      await t.pumpWidget(const SizedBox());
      if (user != null) await repo.saveSession(user);
      final owner = (await repo.diaryOwner())!;
      await t.pumpWidget(
        MaterialApp(home: Scaffold(body: CardLink(repo, owner))),
      );
      await hit('我的卡包');
    }

    Future<void> type(String label, String value) async {
      final f = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == label,
      );
      await t.ensureVisible(f);
      await t.enterText(f, value);
      await t.pumpAndSettle();
    }

    var allowed = false, shown = 0;
    const channel = MethodChannel('yangyang/reminders');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    Future<void> ready() async {
      for (var i = 0; i < 100; i++) {
        await t.pump(const Duration(milliseconds: 100));
        final finder = find.widgetWithText(TextButton, '添加优惠券');
        if (finder.evaluate().isNotEmpty &&
            t.widget<TextButton>(finder).onPressed != null) {
          return;
        }
      }
      fail('本机提醒未就绪');
    }

    if (const bool.fromEnvironment('NATIVE')) {
      await open(await login(n + 4));
      await see('添加免费试用');
      if (await channel.invokeMethod<bool>('authorized') != true) {
        expect(await channel.invokeMethod<bool>('request'), true);
      }
      Future<Map<String, int>> pending() async =>
          (await channel.invokeMapMethod<String, int>('cardReminders'))!;
      Future<void> check(int count) async {
        await ready();
        expect((await pending()).length, count);
      }

      await ready();
      await hit('添加免费试用');
      await type('名称', '虚构排程');
      await hit('到期提醒');
      await type('到期日 YYYY-MM-DD', '2035-03-17');
      await type('提前天数', '1');
      await hit('保存提醒');
      await check(1);
      expect(
        (await pending()).values.single,
        DateTime(2035, 3, 16, 9).millisecondsSinceEpoch,
      );
      await t.pageBack();
      await t.pumpAndSettle();
      expect((await pending()).length, 1);
      await hit('我的卡包');
      await ready();
      await hit('虚构排程');
      await type('提前天数', '2');
      await hit('保存提醒');
      await check(1);
      expect(
        (await pending()).values.single,
        DateTime(2035, 3, 15, 9).millisecondsSinceEpoch,
      );
      await hit('虚构排程');
      await hit('到期提醒');
      await hit('保存提醒');
      await check(0);
      await hit('虚构排程');
      await hit('到期提醒');
      await hit('保存提醒');
      await check(1);
      await hit('标记已取消未付款');
      await check(0);
      await hit('撤销取消');
      await check(1);
      await repo.saveSession(await login(n));
      expect(await pending(), isEmpty);
      await open(await login(n + 4));
      await check(1);
      await repo.signOut();
      expect(await pending(), isEmpty);
      await t.pumpWidget(
        const MaterialApp(home: Scaffold(body: Text('已离开卡包'))),
      );
      await t.pumpAndSettle();
      final live = 'a' * 64, cancelled = 'b' * 64;
      final when = DateTime.now().millisecondsSinceEpoch + 6000;
      Future<void> setAlarm(String id, int due) async {
        expect(
          await channel.invokeMethod<bool>('setCard', {'id': id, 'dueMs': due}),
          true,
        );
      }

      await setAlarm(live, when);
      await setAlarm(cancelled, when);
      await setAlarm(cancelled, 0);
      expect(await pending(), {live: when});
      for (var i = 0; i < 100; i++) {
        await t.pump(const Duration(seconds: 1));
        final received = await channel.invokeListMethod<String>(
          'deliveredCards',
        );
        if (received!.contains(live)) break;
      }
      expect(await channel.invokeListMethod<String>('deliveredCards'), [live]);
      await channel.invokeMethod<void>('clearCards');
      return;
    }
    var fault = true;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'cardReminders') return <String, int>{};
      if (call.method == 'setCard') return true;
      if (call.method == 'show') {
        if (fault) {
          fault = false;
          throw PlatformException(code: 'injected');
        }
        shown++;
      }
      return allowed;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    if (const bool.fromEnvironment('READ_BACK')) {
      expect(await repo.restore(), isNotNull);
      link.offline = true;
      await open();
      await see('暂时无法核对');
      expect(find.textContaining('虚构体验'), findsNothing);
      link.offline = false;
      await hit('刷新卡包');
      await see('虚构体验');
      await see('已标记取消');
      await see('虚构折扣');
      await see('余量 ≤ 80.00 元');
      await see('余量 ≤ 5 次');
      await hit('撤销取消');
      await see('标记已取消未付款');
      await open(await login(n + 4));
      await see('没有匹配');
      expect(find.textContaining('虚构体验'), findsNothing);
      expect(find.textContaining('虚构折扣'), findsNothing);
      return;
    }
    final user = await login(n);
    await open(user);
    await see('虚构蓝卡 · 设置提醒');
    Future<void> configure(
      String title,
      String unit,
      String threshold, [
      String? name,
    ]) async {
      await ready();
      await hit(title);
      if (name != null) await type('名称', name);
      await hit('低余量提醒');
      await type('不超过（$unit）', threshold);
      await hit('到期提醒');
      await type(
        '到期日 YYYY-MM-DD',
        DateTime.now().toIso8601String().split('T').first,
      );
      await type('提前天数', '0');
      await hit('保存提醒');
      await ready();
    }

    await configure('虚构蓝卡 · 设置提醒', '元', '80');
    await see('通知未开启');
    expect(shown, 0);
    allowed = true;
    await hit('核对通知权限');
    await ready();
    expect(shown, 0);
    await see('请重新核对本机设置');

    await hit('核对通知权限');
    await ready();
    expect(shown, 1);
    await hit('核对通知权限');
    await ready();
    expect(shown, 1);
    await configure('虚构次卡 · 设置提醒', '次', '5');
    await configure('添加优惠券', '张', '1', '虚构折扣');
    await configure('添加免费试用', '次', '1', '虚构体验');
    expect(find.textContaining('余量不足 · 今天到期'), findsNWidgets(4));
    final token = user.token;
    Future<Object> snapshot() async => [
      (await api.expenseBooks(token)).toJson(),
      (await api.myCards(token)).toJson(),
    ];
    final before = await snapshot();
    await hit('标记已取消未付款');
    await ready();
    expect(await snapshot(), before);
    expect(find.textContaining('余量不足 · 今天到期'), findsNWidgets(3));
    final c = (await api.myCards(token)).items
        .singleWhere((c) => c.unit == 'cent');
    final op = CardAdjustment(
      reason: '虚构更正',
      card: c.card,
      operation: const Uuid().v4(),
      before: 8000,
      after: 8100,
    );
    await api.adjustCard(op, token);
    await api.adjustCard(op, token);
    await hit('刷新卡包');
    await ready();
    expect(find.textContaining('余量不足 · 今天到期'), findsNWidgets(2));
    expect((await api.myCards(token)).adjustments.length, 1);
  });
}

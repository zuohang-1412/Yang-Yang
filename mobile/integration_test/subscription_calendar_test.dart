import 'package:flutter/services.dart';
import 'package:yangyang/features/card_opening.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Network extends Transport {
  bool offline = false, refund = false, revoked = false;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) throw const ApiFailure('network');
    final data = await super.send(method, path, body: body, token: token);
    if (path == '/v1/expenses' && (refund || revoked)) {
      final b = data['books'].first;
      if (revoked) b['active'] = false;
      if (refund) {
        final e = b['entries'].firstWhere((x) => x['month'] == 202612);
        b['refunds'].add({
          'author': b['owner'],
          'relation': b['relation'],
          'operation': 'fixture',
          'originalAuthor': b['owner'],
          'originalOperation': e['operation'],
          'cents': 24000,
        });
      }
    }
    return data;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('订阅日历与冷启', (t) async {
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

    var allowed = false;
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

    Future<void> add() async {
      await ready();
      await hit('添加订阅');
      await type('订阅名称', '虚构年刊');
      await type('每期金额（元）', '240');
      await type('计划起算日 YYYY-MM-DD', '2032-02-29');
      await hit('保存订阅');
      await ready();
      await see('月均 20.00 元');
      await see('计划 2032-02-29、2033-02-28');
      await see('最近使用 未知');
      expect(find.textContaining('可能闲置'), findsNothing);
      await see('未关联付款 · 实付 0.00 元');
    }

    if (const bool.fromEnvironment('NATIVE')) {
      await open(await login(n + 4));
      await ready();
      expect(await channel.invokeMethod<bool>('authorized'), true);
      Future<void> pending(List<DateTime> dates) async {
        final alarms = await channel.invokeMapMethod<String, int>(
          'cardReminders',
        );
        expect(
          alarms!.values,
          unorderedEquals(dates.map((x) => x.millisecondsSinceEpoch)),
        );
      }

      await hit('添加免费试用');
      await type('名称', '虚构试用');
      await hit('到期提醒');
      await type('到期日 YYYY-MM-DD', '2035-03-17');
      await type('提前天数', '1');
      await hit('保存提醒');
      await ready();
      final card = DateTime(2035, 3, 16, 9), due = DateTime(2032, 2, 29, 9);
      await pending([card]);
      await add();
      await pending([card, due]);
      await hit('暂停下一期提醒');
      await ready();
      await t.pageBack();
      await t.pumpAndSettle();
      await pending([card, DateTime(2033, 2, 28, 9)]);
      await hit('我的卡包');
      await ready();
      await hit('恢复下一期');
      await ready();
      await pending([card, due]);
      await hit('关闭订阅提醒');
      await ready();
      await pending([card]);
      await repo.signOut();
      await pending([]);
      return;
    }
    final alarms = <String, int>{};
    var fault = true;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'cardReminders') return alarms;
      if (call.method == 'setCard') {
        if (allowed && fault) {
          fault = false;
          return false;
        }
        final due = call.arguments['dueMs'] as int;
        if (due == 0) {
          alarms.remove(call.arguments['id']);
        } else {
          alarms[call.arguments['id']] = due;
        }
        return true;
      }
      return allowed;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    if (const bool.fromEnvironment('READ_BACK')) {
      expect(await repo.restore(), isNotNull);
      link.offline = true;
      await open();
      await see('暂时无法核对');
      expect(find.textContaining('虚构年刊'), findsNothing);
      link.offline = false;
      await hit('刷新卡包');
      await ready();
      await see('下一期已暂停');
      await see('202612 已核对实付 240.00 元');
      await open(await login(n + 4));
      await ready();
      expect(find.textContaining('虚构年刊'), findsNothing);
      return;
    }
    final user = await login(n);
    await open(user);
    Future<Object> snapshot() async => [
      (await api.expenseBooks(user.token)).toJson(),
      (await api.myCards(user.token)).toJson(),
    ];
    final before = await snapshot();
    await add();
    await see('通知未开启');
    expect(alarms, isEmpty);
    allowed = true;
    await hit('核对通知权限');
    await see('系统排程未确认');
    await hit('核对通知权限');
    await ready();
    expect(alarms.length, 1);
    link.offline = true;
    await hit('核对已有付款');
    await see('请联网后重新核对付款');
    link.offline = false;
    await hit('核对已有付款');
    await hit('疑似固定账单 · 虚构年刊 · 202612');
    await ready();
    await see('202612 已核对实付 240.00 元');
    await hit('暂停下一期提醒');
    await ready();
    await see('下一期已暂停');
    await see('计划 2032-02-29、2033-02-28');
    expect(
      alarms.values.single,
      DateTime(2033, 2, 28, 9).millisecondsSinceEpoch,
    );
    for (final refund in [true, false]) {
      link.refund = refund;
      link.revoked = !refund;
      await hit('核对通知权限');
      await ready();
      await see('部分付款无法核实');
      expect(find.textContaining('已核对实付 240.00'), findsNothing);
    }
    link.revoked = false;
    await hit('核对通知权限');
    await ready();
    await see('202612 已核对实付 240.00 元');
    final today = DateTime.now();
    final delta = (today.year - 2026) * 12 + today.month - 12;
    for (var i = 0; i < delta.abs(); i++) {
      await hit(delta > 0 ? '上月' : '下月');
    }
    await see('2026 年 12 月');
    await see('本月已核对实付 240.00 元');
    await hit('下月');
    await see('2027 年 1 月');
    await see('本月已核对实付 0.00 元');
    await hit('添加订阅');
    await type('订阅名称', '虚构月报');
    await hit('按年');
    await type('每期金额（元）', '12');
    await type('计划起算日 YYYY-MM-DD', '2025-01-31');
    await type('最近使用 YYYY-MM-DD（选填）', '2025-02-01');
    await hit('保存订阅');
    await ready();
    await see('可能闲置');
    await see('31 日 · 虚构月报 · 计划 12.00');
    await hit('下月');
    await see('28 日 · 虚构月报 · 计划 12.00');
    await hit('添加订阅');
    await type('订阅名称', '虚构画册');
    await type('每期金额（元）', '120');
    await type('计划起算日 YYYY-MM-DD', '2027-02-03');
    await hit('保存订阅');
    await ready();
    await see('月均参考 22.00 元 · 计划合计 132.00 元');
    expect(
      t.getTopLeft(find.textContaining('3 日 · 虚构画册')).dy,
      lessThan(t.getTopLeft(find.textContaining('28 日 · 虚构月报')).dy),
    );
    await see('本月已核对实付 0.00 元');
    expect(await snapshot(), before);
  });
}

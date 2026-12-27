import 'package:yangyang/features/card_opening.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Network extends Transport {
  int writes = 0;
  bool offline = false, lose = true;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) {
    if (path == '/v1/me/cards' && method == 'POST') writes++;
    if (offline) throw const ApiFailure('network');
    return super.send(method, path, body: body, token: token).then((
      result,
    ) async {
      if (lose && path.startsWith('/v1/me/cards') && method == 'POST') {
        lose = false;
        throw const ApiFailure('network');
      }
      return result;
    });
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('两位家长确认同场与冷启', (t) async {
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
      return api.login(
        PasswordLogin(
          phone: d['phone'],
          password: d['password'],
          device: n == 8611 ? 'android' : 'ios',
        ),
      );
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

    const cold = bool.fromEnvironment('READ_BACK');
    final buyer = n == 8611;
    if (cold) {
      expect(await repo.restore(), isNotNull);
      await open();
    } else {
      await open(await login(buyer ? 8611 : 8612));
    }
    await hit('共同课次');
    await see('共享课次并记');
    if (cold) {
      await see('余 12 次');
      final owner = (await repo.diaryOwner())!;
      await repo.authenticatedOwner(owner, (api, t) async {
        final rows = (await api.expenseBooks(t)).books.single.entries;
        expect(rows.single.cents, 120000);
        expect((await api.lessonList(t)).courses.single.events.length, 1);
      });
      await see('最近使用未知');
      expect(find.textContaining('距上次记录'), findsNothing);
      await hit('查看课次与更正记录');
      await see('双方已确认');
      await see(buyer ? '已撤销 · 对方' : '已撤销 · 本人');
      await see('11 → 12 次 · 课程取消');
      await repo.saveSession(await login(8624));
      await t.pumpAndSettle();
      expect(find.textContaining('余 12 次'), findsNothing);
      expect(find.textContaining('课程取消'), findsNothing);
      await open();
      await hit('共同课次');
      await see('暂无有效共同关系');
      final cardOwner = buyer ? 8615 : 8618;
      await open(await login(cardOwner));
      await see('没有匹配');
      link.lose = false;
      await hit('补录旧卡');
      await type('卡名', '星云');
      await type('商家或银行', '虚构小店');
      await type('手填条码（可选）', '00123');
      await type('剩余金额（元）', '80');
      await hit('保存旧卡');
      await see('80.00 元');
      await hit('更正余额或余次');
      await type('更正后金额（元）', '68');
      await type('更正原因', '原卡核对');
      await see('80.00 元 → 68.00 元');
      link.lose = true;
      await hit('确认更正');
      await hit('按原请求重试更正');
      await see('80.00 元 → 68.00 元 · 原卡核对');
      await see('00123');
      await open(await login(cardOwner + 1));
      await see('没有匹配');
      expect(find.textContaining('原卡核对'), findsNothing);
      expect(find.textContaining('00123'), findsNothing);
      return;
    }
    if (buyer) {
      await type('购课次数', '12');
      await type('实付元', '1200');
      await hit('共享课次并记');
      await hit('按原请求重试');
      await see('最近使用未知');
      await hit('满 30 天未用时提醒我');
      await see('最近使用未知');
      expect(find.textContaining('距上次记录'), findsNothing);
      await type('开课时间 YYYY-MM-DD HH:mm', '2025-01-01 09:00');
      link.offline = true;
      await hit('确认已出席');
      link.offline = false;
      link.lose = true;
      await hit('按原请求重试');
      await see('回执待核对');
      await hit('按原请求重试');
      await see('距上次记录');
    } else {
      await see('余 11 次');
      expect(find.textContaining('距上次记录'), findsNothing);
      await hit('最近使用 2025');
      await hit('确认同场');
      await hit('按原请求重试');
      await see('余 11 次');
      await hit('最近使用 2025');
      await see('双方已确认');
      await hit('撤销误扣');
      await type('更正原因', '课程取消');
      link.offline = true;
      await hit('确认恢复一次');
      link.offline = false;
      link.lose = true;
      await hit('按原请求重试');
      await see('回执待核对');
      await hit('按原请求重试');
      await see('余 12 次');
      return;
    }
    await see('余 11 次');
  });
}

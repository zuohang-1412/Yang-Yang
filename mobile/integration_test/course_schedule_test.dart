import 'package:uuid/uuid.dart';
import 'package:yangyang/features/card_opening.dart' show CardLink;
import 'package:yangyang/main.dart' as app;
import 'package:yangyang/features/course_schedule.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Network extends Transport {
  Future<void> Function()? alongside;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) {
    final write = super.send(method, path, body: body, token: token);
    final second = alongside;
    if (second != null &&
        path.endsWith('/lessons/change') &&
        body?['action'] == 'attend') {
      alongside = null;
      return Future.wait<void>([write.then<void>((_) {}), second()])
          .then<Map<String, dynamic>>((_) => throw const ApiFailure('network'));
    }
    return write;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('课表与旧课包核销、本人课表隔离', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = _Network();
    addTearDown(link.close);
    const n = int.fromEnvironment('YY_FIXTURE');
    expect(n, inInclusiveRange(9100, 9390));
    expect(Uri.parse(Transport.origin).host, '127.0.0.1');
    final api = ApiClient(link);
    final repo = IdentityRepository(api, vault);
    Future<SignIn> login(int number) async {
      final d = await link.send('GET', '/fixture/$number');
      return api.login(
        PasswordLogin(
          phone: d['phone'],
          password: d['password'],
          device: n % 20 == 0 ? 'android' : 'ios',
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
      await t.pumpWidget(MaterialApp(home: CourseSchedule(repo, owner)));
      await see('按周排课');
    }

    Future<void> fill(String name, String start, String end) async {
      var i = 0;
      for (final v in [name, start, end]) {
        await t.enterText(find.byType(TextField).at(i++), v);
      }
      await hit('按周排课');
    }

    Future<void> refresh() async {
      await t.tap(find.byTooltip('刷新课表'));
      await see('按周排课');
    }

    const read = bool.fromEnvironment('READ_BACK');
    if (read) {
      app.main();
      await t.pump(const Duration(seconds: 1));
      await t.pumpAndSettle();
      for (final label in ['时光', '全部分类', '待办', '课程与课次']) {
        final item = find.text(label).last;
        await t.ensureVisible(item);
        await t.pumpAndSettle();
        await t.tap(item);
        await t.pump(const Duration(milliseconds: 400));
        await t.pumpAndSettle();
      }
      await see('画画 · 出席已撤销');
      await see('计划已取消');
      await see('本机已安排课前提醒');
      expect(await coursePending(), hasLength(1));
      final pack = await repo.authenticatedOwner(
        (await repo.diaryOwner())!,
        (a, t) async => (await a.timetable(t)).packs.single.course,
      );
      final outsider = await login(n + 10);
      await expectLater(
        api.confirmLesson(
          Attendance(
            course: pack,
            operation: const Uuid().v4(),
            slot: '2025-01-01 09:00',
          ),
          outsider.token,
        ),
        throwsA(isA<ApiFailure>()),
      );
      final kid = await login(n + 2);
      await expectLater(
        api.confirmLesson(
          Attendance(
            course: pack,
            operation: const Uuid().v4(),
            slot: '2025-01-01 09:00',
          ),
          kid.token,
        ),
        throwsA(isA<ApiFailure>()),
      );
      await repo.authenticatedOwner(
        (await repo.diaryOwner())!,
        (a, t) => link.send('POST', '/fixture/revoke', token: t),
      );
      await refresh();
      await see('暂无课程');
      expect(await coursePending(), isEmpty);
      await open(kid);
      expect(find.textContaining('课包'), findsNothing);
      await fill('拼读', '2025-02-01 10:00', '2025-02-01');
      await see('拼读 · 计划中');
      await hit('确认出席');
      await see('拼读 · 已出席');
      await hit('撤销出席');
      await see('拼读 · 出席已撤销');
      await fill('独立课', '2030-04-01 10:00', '2030-04-01');
      await hit('课前提醒');
      await see('本机已安排课前提醒');
      await open(outsider);
      expect(await coursePending(), isEmpty);
      expect(find.textContaining('拼读'), findsNothing);
      expect(find.textContaining('画画'), findsNothing);
      final relation = (await api.expenseBooks(outsider.token))
          .books
          .single
          .relation;
      await api.buyLessons(
        LessonPurchase(
          operation: const Uuid().v4(),
          relation: relation,
          count: 12,
          cents: 120000,
        ),
        outsider.token,
      );
      final owner = (await repo.diaryOwner())!;
      await t.pumpWidget(
        MaterialApp(home: Scaffold(body: CardLink(repo, owner))),
      );
      await hit('我的卡包');
      await hit('共同课次');
      await see('购课时本人实付 1200.00 元');
      await see('购课单次成本约 100.00 元');
      return;
    }
    final me = await login(n);
    await open(me);
    await hit('课包 ');
    await fill('画画', '2025-01-01 09:00', '2025-01-15');
    await see('画画 · 计划中');
    expect(find.text('画画 · 计划中'), findsNWidgets(3));
    await hit('按周排课');
    await see('同场已有安排');
    await refresh();
    await hit('取消计划');
    await see('计划已取消');
    final other = await login(n + 1);
    final pack = (await api.timetable(other.token)).packs.single.course;
    link.alongside = () => api.confirmLesson(
      Attendance(
        course: pack,
        slot: '2025-01-08 09:00',
        operation: const Uuid().v4(),
      ),
      other.token,
    );
    await hit('确认出席并核销一次');
    await hit('原请求重试');
    await see('画画 · 已出席');
    await see('余 0 次');
    expect(
      (await api.lessonList(other.token)).courses.single.events.single.both,
      isTrue,
    );
    await hit('确认出席并核销一次');
    await see('余次已用完');
    await refresh();
    await hit('撤销出席');
    await t.enterText(find.byType(TextField).last, '当天停课');
    await hit('确认恢复一次');
    await see('画画 · 出席已撤销');
    await see('余 1 次');
    await fill('合唱', '2030-02-01 09:00', '2030-02-08');
    await see('合唱 · 计划中');
    await hit('课前提醒');
    await see('本机已安排课前提醒');
    expect(await coursePending(), hasLength(1));
    await hit('关闭提醒');
    await see('按周排课');
    expect(await coursePending(), isEmpty);
    await hit('课前提醒');
    await see('本机已安排课前提醒');
    await hit('取消计划');
    await see('合唱 · 计划已取消');
    expect(await coursePending(), isEmpty);
    await hit('课前提醒');
    await see('本机已安排课前提醒');
  });
}

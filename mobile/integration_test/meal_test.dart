import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('F07 两家点名，逐人确认聚餐', (t) async {
    await Future<void>.delayed(const Duration(seconds: 2));

    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = Transport();
    addTearDown(link.close);
    final repo = IdentityRepository(ApiClient(link), vault);
    await repo.login('13900009830', 'fictional-test-9830');
    final homes = (await repo.authenticated(
      (a, t) => a.readCalendar(const CalendarSearch(query: ''), t),
    )).items;
    Future<void> settle() async {
      await t.pump(const Duration(seconds: 1));
      await t.pumpAndSettle();
    }

    Future<void> tap(String label) async {
      final f = find.text(label).first;
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await settle();
    }

    await t.pumpWidget(
      ProviderScope(
        overrides: [identityProvider.overrideWithValue(repo)],
        child: const YangYangApp(),
      ),
    );
    await settle();
    await tap('私人日记');
    final list = t.widget<ListView>(find.byType(ListView).last).controller!;
    list.jumpTo(list.position.maxScrollExtent);
    await settle();
    await tap('待办');

    await tap('今天');
    await tap('共享日历');
    expect(find.text('收起今天'), findsNothing);
    await tap('个人视图');
    await tap('为跨家聚餐挑时间');
    for (final h in homes) {
      await tap('参加 · ${h.name} · ${h.selfRef.substring(0, 5)}');
      final p = h.people.singleWhere((p) => p.name == '奶奶');
      await tap('${p.name} · ${p.ref}');
    }
    const hour = int.fromEnvironment('MEAL_HOUR', defaultValue: 18);
    if (hour != 18) {
      await tap('18 时');
      await tap('$hour 时');
    }
    await tap('比对忙闲');
    expect(find.textContaining('待核对\n'), findsOneWidget);
    expect(find.textContaining('未授权聚餐'), findsNothing);
    final other = homes.last.people.singleWhere((p) => p.name == "奶奶");
    await tap("奶奶 · ${other.ref}");
    expect(find.text("核对聚餐邀请 · ${other.ref}"), findsNothing);
    final ref = homes.first.people.singleWhere((p) => p.name == '奶奶').ref;
    await tap('核对聚餐邀请 · $ref');
    expect(find.textContaining('双方仅可见'), findsOneWidget);
    expect(find.textContaining('私密小院'), findsNothing);
    await tap('确认只发给此人');
    expect(find.textContaining('已发送 · 奶奶'), findsOneWidget);
    await tap('${homes.first.name} · ${homes.first.selfRef.substring(0, 5)}');
    await tap('个人视图');
    expect(find.textContaining('待核对\n'), findsNothing);
    expect(find.text('为跨家聚餐挑时间'), findsOneWidget);
  });
}

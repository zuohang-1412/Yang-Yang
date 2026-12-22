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
  testWidgets('F07 两家点名，仅比对忙闲', (t) async {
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
      final p = h.people.lastWhere((p) => p.ref != h.selfRef);
      await tap('${p.name} · ${p.ref}');
    }
    await tap('比对忙闲');
    expect(find.textContaining('待核对\n'), findsOneWidget);
    expect(find.textContaining('未授权聚餐'), findsNothing);
    await tap('${homes.first.name} · ${homes.first.selfRef.substring(0, 5)}');
    await tap('个人视图');
    expect(find.textContaining('待核对\n'), findsNothing);
    expect(find.text('为跨家聚餐挑时间'), findsOneWidget);
  });
}

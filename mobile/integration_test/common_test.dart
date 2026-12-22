import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'package:yangyang/features/calendar.dart';

import 'sharing_test.dart' show Offline;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('共享日历共同周授权', (t) async {
    await Future<void>.delayed(const Duration(seconds: 2));
    final n = Platform.isIOS ? 6520 : 6510;
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    const marker = 'test.calendar.093';
    final cold = await vault.read(key: marker) == 'restart';
    final link = cold ? Offline() : Transport(), peer = Transport();
    addTearDown(link.close);
    addTearDown(peer.close);
    final repo = IdentityRepository(ApiClient(link), vault);
    if (!cold) await repo.login('1390000${n + 1}', 'fictional-test-${n + 1}');
    final api = ApiClient(peer);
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
    if (cold) {
      await tap('共享日历');
      expect(find.textContaining('周末散步'), findsNothing);
      expect(find.textContaining('未确认草稿'), findsNothing);
      expect(find.textContaining('共同空闲 ·'), findsNothing);
      await vault.delete(key: marker);
      debugPrint('COMMON_OFFLINE_OK');
      return;
    }
    final session = await api.login(
      PasswordLogin(
        phone: '1390000$n',
        password: 'fictional-test-$n',
        device: Platform.operatingSystem,
      ),
    );
    const q = CalendarSearch(query: '');
    final mine = (await repo.authenticated((a, t) => a.readCalendar(q, t)))
        .items
        .single
        .selfRef;
    final w = commonMonday() + 604800000;
    Future<void> change(String action) async {
      final h = (await api.readCalendar(q, session.token)).items.single;
      expect(
        (await api.commonWeek(
          CommonWeek(
            owner: h.selfRef,
            peer: mine,
            monday: w,
            zone: 'Asia/Shanghai',
            action: action,
            revision: h.revision,
          ),
          session.token,
        )).saved,
        isTrue,
      );
    }

    final partner = (await api.readCalendar(
      q,
      session.token,
    )).items.single.selfRef;
    await change('revoke');
    await tap('共享日历');
    await tap('找共同空闲时间');
    for (final f in [find.textContaining(' · $partner').first]) {
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await settle();
    }
    await tap('后一周');
    final date = DateTime.fromMillisecondsSinceEpoch(
      w + 28800000,
      isUtc: true,
    ).toString().substring(0, 10);
    final week = find.textContaining('$date 至').first;
    await t.ensureVisible(week);
    await t.pumpAndSettle();
    await t.tap(week);
    await settle();
    await tap('同意所选周仅分享忙闲');
    expect(find.textContaining('本人已授权 ·'), findsWidgets);
    await tap('核对共同空闲');
    expect(find.textContaining('共同空闲 ·'), findsNothing);
    await change('allow');
    await tap('核对共同空闲');
    expect(find.textContaining('共同空闲 ·'), findsWidgets);
    await change('revoke');
    await tap('核对共同空闲');
    expect(find.textContaining('共同空闲 ·'), findsNothing);
    await change('allow');
    await tap('核对共同空闲');
    expect(find.textContaining('共同空闲 ·'), findsWidgets);
    await vault.write(key: marker, value: 'restart');
    debugPrint('COMMON_ONLINE_OK');
  });
}

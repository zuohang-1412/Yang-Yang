import 'dart:io';

import 'package:material_ui/material_ui.dart' show TextFormField;

import 'package:flutter/foundation.dart' show debugPrint;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import '../test/family_support.dart';

class Offline extends Transport {
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async => throw const ApiFailure('network');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('按条预览、取消、确认和撤回', (t) async {
    await Future<void>.delayed(const Duration(seconds: 2));
    final n = int.fromEnvironment(
      'YY_PAIR',
      defaultValue: Platform.isIOS ? 9640 : 9630,
    );
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final marker = 'test.sharing.$n';
    if (await vault.read(key: marker) == 'restart') {
      final offline = Offline();
      addTearDown(offline.close);
      final repo = IdentityRepository(ApiClient(offline), vault);
      expect(await vault.read(key: IdentityRepository.sessionKey), isNotNull);
      await t.pumpWidget(
        ProviderScope(
          overrides: [identityProvider.overrideWithValue(repo)],
          child: const YangYangApp(),
        ),
      );
      await t.pumpAndSettle();
      expect(find.textContaining('102 cm'), findsNothing);
      expect(find.textContaining('确认共享'), findsNothing);
      await vault.delete(key: marker);
      debugPrint('SHARING_OFFLINE_OK');
      return;
    }
    final link = Transport(), peer = Transport();
    addTearDown(link.close);
    addTearDown(peer.close);
    final repo = IdentityRepository(ApiClient(link), vault);
    final api = ApiClient(peer);
    await repo.login('1390000${n + 1}', 'fictional-test-${n + 1}');
    final session = await api.login(
      PasswordLogin(
        phone: '1390000$n',
        password: 'fictional-test-$n',
        device: Platform.operatingSystem,
      ),
    );
    Future<List<GrowthRecord>> received() async =>
        (await api.myGrowth(session.token)).items
            .singleWhere((c) => c.shared)
            .entries;
    await t.pumpWidget(
      ProviderScope(
        overrides: [identityProvider.overrideWithValue(repo)],
        child: const YangYangApp(),
      ),
    );
    Future<void> settle() async {
      await t.pump(const Duration(seconds: 1));
      await t.pumpAndSettle();
    }

    await settle();
    for (final label in ['孩子的档案', '本家成长代记', '登记身高体重']) {
      await tapText(t, label);
      await settle();
    }
    await t.enterText(find.byType(TextFormField).at(2), '102');
    await tapText(t, '核对单位');
    await tapText(t, '确认记录');
    await settle();
    Future<void> tap(String prefix) async {
      final f = find.textContaining(prefix).first;
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await settle();
    }

    await tap('预览共享给');
    expect(find.textContaining('身高 102 cm ·'), findsWidgets);
    await tapText(t, '取消');
    expect(await received(), isEmpty);
    await tap('预览共享给');
    await tapText(t, '确认共享');
    await settle();
    expect((await received()).single.fact, contains('身高 102 cm · 体重 未记录'));
    await tap('停止共享给');
    await tapText(t, '确认停止');
    await settle();
    expect(await received(), isEmpty);
    await tap('预览共享给');
    await vault.write(key: marker, value: 'restart');
    debugPrint('SHARING_ONLINE_OK');
  });
}

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/care/presentation/care_screen.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'family_support.dart';

void main() {
  testWidgets('同名两家分别暂存示例，升级保留旧稿，重授不能借用旧请求', (t) async {
    const vault = FlutterSecureStorage();
    final base = 'care.pending.${sha256.convert(utf8.encode("demo"))}';
    final now = DateTime.now().toUtc();
    final old = jsonEncode([
      'old',
      'sleep',
      'old-id',
      '旧稿',
      now.millisecondsSinceEpoch,
    ]);
    FlutterSecureStorage.setMockInitialValues({
      IdentityRepository.sessionKey: 'demo',
      base: old,
    });
    var offline = false;
    var renewed = false;
    var writes = 0;
    final client = MockClient((r) async {
      if (offline) throw ClientException('offline');
      Response ok(List items) =>
          Response.bytes(utf8.encode(jsonEncode({'items': items})), 200);
      if (r.url.path == '/v1/care-options' || r.url.path == '/v1/care-grants') {
        return ok([]);
      }
      if (r.url.path == '/v1/care-samples') {
        writes++;
        return ok([]);
      }
      expect(r.url.path, '/v1/care-grants/household');
      final id = jsonDecode(r.body)['familyId'];
      return ok([
        {
          'grantId': renewed ? 'new' : id,
          'direction': 'received',
          'familyName': '小家',
          'childName': '暖暖',
          'senderName': '豆豆',
          'recipientName': '小禾',
          'role': 'maternal_grandmother',
          'category': 'sleep',
          'access': 'record',
          'status': 'accepted',
          'revokedAt': '',
          'invitationTail': id,
          'startsAt': now
              .subtract(const Duration(minutes: 2))
              .toIso8601String(),
          'endsAt': now.add(const Duration(hours: 1)).toIso8601String(),
        },
      ]);
    });
    addTearDown(client.close);
    final repo = IdentityRepository(ApiClient(Transport(client)), vault);
    Future<void> open(String? family) async {
      await t.pumpWidget(const SizedBox());
      await t.pumpWidget(
        ProviderScope(
          overrides: [identityProvider.overrideWithValue(repo)],
          child: MaterialApp(home: CareScreen(family: family)),
        ),
      );
      await t.pumpAndSettle();
    }

    for (final id in ['first', 'second']) {
      offline = false;
      await open(id);
      expect(find.textContaining('待核验草稿 · 旧稿'), findsNothing);
      offline = true;
      await open(id);
      await tapText(t, '暂存睡眠 · 小家 · 暖暖 · $id');
      expect(jsonDecode((await vault.read(key: '$base.home.$id'))!)[0], id);
    }
    final pending = await vault.read(key: '$base.home.second');
    offline = false;
    await open('first');
    await t.tap(find.byTooltip('刷新照护权限'));
    await t.pumpAndSettle();
    await tapText(t, '放弃补交');
    expect(await vault.read(key: '$base.home.first'), isNull);
    expect(await vault.read(key: '$base.home.second'), pending);
    renewed = true;
    await open('second');
    await tapText(t, '核对后补交');
    expect(find.textContaining('未补交'), findsOneWidget);
    expect(writes, 0);
    expect(await vault.read(key: base), old);
    await open(null);
    expect(find.textContaining('待核验草稿 · 旧稿'), findsOneWidget);
  });
}

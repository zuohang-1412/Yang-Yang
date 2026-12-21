import 'package:integration_test/integration_test.dart';

import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/care/presentation/care_screen.dart';
import 'package:yangyang/features/family/presentation/content_screen.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

// Isolate the simulated family endpoints, retaining actual device storage.
Future<void> offlineFamily(WidgetTester t, int phase) async {
  final now = DateTime.now().toUtc();
  int writes = 0;
  String? action;
  final client = MockClient((request) async {
    http.Response ok(Object data) =>
        http.Response.bytes(utf8.encode(jsonEncode(data)), 200);
    if (request.url.path.endsWith('care-samples')) writes++;
    if (phase == 1 || phase == 2 || phase == 4) {
      throw http.ClientException('offline');
    }
    if (request.url.path.endsWith('care-grants')) {
      return ok({
        'items': [
          if (phase == 0)
            {
              'grantId': 'original',
              'direction': 'received',
              'familyName': '小家',
              'childName': '豆豆',
              'senderName': '小禾',
              'invitationTail': 'ABC123',
              'recipientName': '云姨',
              'role': 'maternal_grandmother',
              'category': 'sleep',
              'access': 'record',
              'startsAt': now
                  .subtract(const Duration(minutes: 10))
                  .toIso8601String(),
              'endsAt': now.add(const Duration(hours: 1)).toIso8601String(),
              'status': 'accepted',
              'revokedAt': '',
            },
        ],
      });
    }
    if (request.url.path.endsWith('care-options')) return ok({'items': []});
    if (request.method == 'POST') {
      action = jsonDecode(request.body)['key'];
      return ok({'result': '虚构原件'});
    }
    return ok({
      'trash': [],
      'items': [
        if (phase == 0)
          const ContentRow(
            familyId: 'home01',
            creator: 'owner1',
            recipient: 'editor',
            asset: 'spring',
            album: 'a',
            home: 'h',
            name: 'n',
            outgoing: false,
            permissions: 'view,download',
            approvals: '',
            recordText: '',
            scope: '',
            affected: 0,
            recordVersion: 0,
            grants: [
              Grant(key: 'view', revision: 1),
              Grant(key: 'download', revision: 1),
            ],
          ).toJson(),
      ],
    });
  });
  addTearDown(client.close);
  final repo = IdentityRepository(
    ApiClient(Transport(client)),
    const FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    ),
  );
  Future<void> show(Widget page) async {
    await t.pumpWidget(
      ProviderScope(
        key: UniqueKey(),
        overrides: [identityProvider.overrideWithValue(repo)],
        child: MaterialApp(home: page),
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> waitFor(Finder f) async {
    for (int i = 0; i < 100 && f.evaluate().isEmpty; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(f, findsWidgets);
  }

  Future<void> press(String label) async {
    final f = find.text(label);
    await waitFor(f);
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
  }

  await show(const ContentScreen());
  if (phase == 0) {
    await press('使用下载');
    await t.pump(const Duration(seconds: 1));
    expect(action, 'download');
  }
  if (phase <= 2) {
    await waitFor(find.text('虚构原件'));
    if (phase > 0) expect(find.textContaining('授权可能已变'), findsOneWidget);
  } else {
    await t.pump(const Duration(seconds: 1));
    await t.pumpAndSettle();
    expect(find.text('虚构原件'), findsNothing);
  }
  await show(const CareScreen());
  if (phase == 0) await waitFor(find.text('查看照护示例'));
  if (phase == 1) await press('暂存睡眠 · 小家 · 豆豆 · ABC123');
  if (phase >= 1 && phase <= 3) await waitFor(find.textContaining('待核验草稿'));
  if (phase == 3) {
    await press('核对后补交');
    await waitFor(find.textContaining('未补交'));
  }
  expect(writes, 0);
  await t.pumpWidget(const SizedBox.shrink());
  debugPrint('family phase $phase passed');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => Future<void>.delayed(const Duration(seconds: 3)));
  testWidgets('本机已下载资料与照护待核验草稿', (t) async {
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    const marker = String.fromEnvironment(
      'YY_FAMILY_RUN',
      defaultValue: 'family.811.1',
    );
    final phase = int.parse(await vault.read(key: marker) ?? '0');
    expect(await vault.read(key: IdentityRepository.sessionKey), isNotNull);
    expect(phase, lessThan(5));
    await offlineFamily(t, phase);
    await vault.write(key: marker, value: '${phase + 1}');
  });
}

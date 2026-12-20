import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/family/presentation/content_screen.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

void main() {
  test('重授权不复活旧索引、预览和待发，另一动作保留', () {
    ContentRow row(int revision) => ContentRow(
      familyId: 'family',
      creator: 'owner1',
      recipient: 'target',
      asset: 'group',
      album: 'a',
      home: 'h',
      name: 'n',
      outgoing: false,
      permissions: 'share,transfer',
      approvals: '',
      grants: [
        Grant(key: 'share', revision: revision),
        const Grant(key: 'transfer', revision: 0),
      ],
    );
    final before = row(0);
    final after = row(1);
    final cache = ContentCache()..reconcile([before]);
    for (final a in cache.index) {
      cache.pending.add(a);
      cache.previews[a] = 'preview';
    }
    cache.reconcile([after]);
    final keep = access(before, 'transfer');
    expect(cache.index, {keep, access(after, 'share')});
    expect(cache.pending, {keep});
    expect(cache.previews, {keep: 'preview'});
  });

  testWidgets('断网重连先核权，仅发送独立有效任务，后台轮询清理预览和队列', (t) async {
    FlutterSecureStorage.setMockInitialValues({
      'yangyang.development.session': 'mock',
    });
    final keys = ['view', 'share', 'transfer'];
    final calls = <String>[];
    var offline = false;
    final client = MockClient((r) async {
      if (offline) throw http.ClientException('offline');
      if (r.method == 'GET') {
        calls.add('list');
        return http.Response(
          jsonEncode({
            'items': [
              {
                'creator': 'owner1',
                'recipient': 'target',
                'familyId': 'family',
                'asset': 'spring',
                'album': 'a',
                'home': 'h',
                'name': 'n',
                'outgoing': false,
                'permissions': keys.join(','),
                'approvals': '',
                'grants': [
                  for (final key in keys) {'key': key, 'revision': 0},
                ],
              },
            ],
          }),
          200,
        );
      }
      final key = jsonDecode(r.body)['key'];
      calls.add(key);
      return http.Response(jsonEncode({'result': 'result-$key'}), 200);
    });
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          identityProvider.overrideWithValue(
            IdentityRepository(
              ApiClient(Transport(client)),
              const FlutterSecureStorage(),
            ),
          ),
        ],
        child: const MaterialApp(home: ContentScreen()),
      ),
    );
    await t.pumpAndSettle();
    Future<void> tap(String label) async {
      expect(find.text(label), findsOneWidget);
      await t.tap(find.text(label));
      await t.pumpAndSettle();
    }

    await tap('使用查看');
    await tap('暂存分享');
    await tap('暂存转交');
    expect(find.text('result-view'), findsOneWidget);
    offline = true;
    calls.clear();
    await tap('核权并发送（2）');
    expect(calls, isEmpty);
    expect(find.text('result-view'), findsNothing);
    keys.remove('share');
    offline = false;
    await tap('核权并发送（2）');
    expect(calls, ['list', 'transfer']);
    expect(find.text('使用查看'), findsOneWidget);
    expect(find.text('使用分享'), findsNothing);
    await tap('使用查看');
    await tap('暂存转交');
    keys.clear();
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    for (final label in [
      '使用查看',
      'result-view',
      'result-transfer',
      '核权并发送（1）',
    ]) {
      expect(find.text(label), findsNothing);
    }
    await t.pumpWidget(const SizedBox());
  });
}

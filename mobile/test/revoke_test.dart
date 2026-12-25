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
  test('旧回执不能清除同一记录后写的加密草稿', () async {
    const key = 'yy.edit.family.editor.author.spring.0.0';
    final raw = jsonEncode({'operation': 'new', 'text': '虚构新稿', 'version': 1});
    FlutterSecureStorage.setMockInitialValues({key: raw});
    await acknowledgeDraft(key, 'old');
    expect(await drafts.read(key: key), raw);
    await acknowledgeDraft(key, 'new');
    expect(await drafts.read(key: key), isNull);
  });

  testWidgets('共同记录冲突保留输入，恢复前检查最新权限，换号立即锁定', (t) async {
    FlutterSecureStorage.setMockInitialValues({
      IdentityRepository.sessionKey: 'mock',
    });
    var version = 0;
    var allowed = true;
    var offline = false;
    final operations = <String>[];
    final client = MockClient((r) async {
      if (offline) throw http.ClientException('offline');
      if (r.method == 'POST') {
        final body = jsonDecode(r.body);
        operations.add(body['operation']);
        version = 1;
        return http.Response('{}', 404);
      }
      final row = ContentRow(
        familyId: 'home01',
        creator: 'owner1',
        recipient: 'editor',
        asset: 'spring',
        album: 'a',
        home: 'h',
        name: 'n',
        outgoing: false,
        permissions: 'view,edit',
        approvals: '',
        recordText: 'original$version',
        scope: '',
        affected: 0,
        recordVersion: version,
        grants: const [
          Grant(key: 'view', revision: 0),
          Grant(key: 'edit', revision: 0),
        ],
      );
      return http.Response(
        jsonEncode({
          'trash': [],
          'items': [if (allowed) row.toJson()],
        }),
        200,
      );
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
      final target = find.text(label);
      await t.ensureVisible(target);
      await t.pumpAndSettle();
      await t.tap(target);
      await t.pumpAndSettle();
    }

    expect(find.text('修改共同记录'), findsNothing);
    await tap('春游 · 来自n');
    await tap('修改共同记录');
    await t.enterText(find.byType(TextField), 'private');
    await tap('保存共同记录');
    await tap('保存共同记录');
    expect(operations, hasLength(2));
    expect(operations.first, operations.last);
    expect(find.text('private'), findsOneWidget);
    await tap('取消修改');
    await tap('修改共同记录');
    expect(find.textContaining('输入会在本机单独暂存'), findsOneWidget);
    await t.enterText(find.byType(TextField), '新版试写');
    await t.pumpAndSettle();
    const key = 'yy.edit.home01.editor.owner1.spring.0.0';
    expect(jsonDecode((await drafts.read(key: key))!)['text'], 'private');
    expect(jsonDecode((await drafts.read(key: '$key.input'))!)['text'], '新版试写');
    await t.enterText(find.byType(TextField), '');
    await tap('取消修改');
    expect(await drafts.read(key: '$key.input'), isNull);
    expect(jsonDecode((await drafts.read(key: key))!)['text'], 'private');
    await tap('修改共同记录');
    offline = true;
    await tap('恢复本机私密草稿');
    expect(find.text('private'), findsNothing);
    // 明确跨过权限轮询周期，断网必须收起编辑器。联网复核后重新打开。
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    expect(find.text('请联网核权后重试'), findsOneWidget);
    expect(find.text('恢复本机私密草稿'), findsNothing);
    offline = false;
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    await tap('春游 · 来自n');
    await tap('修改共同记录');
    await tap('恢复本机私密草稿');
    expect(find.text('private'), findsOneWidget);
    allowed = false;
    await tap('恢复本机私密草稿');
    expect(find.text('private'), findsNothing);
    IdentityRepository.sessionRevision.value++;
    await t.pumpAndSettle();
    expect(find.textContaining('original'), findsNothing);
    await t.pumpWidget(const SizedBox.shrink());
  });

  test('私密草稿恢复绑定成员、家庭、条目、版本和两项有效授权', () {
    ContentRow item({
      int version = 0,
      int edit = 0,
      int view = 0,
      String home = 'a',
      String who = 'b',
      String asset = 'spring',
      bool revoked = false,
    }) => ContentRow(
      recordText: '示例',
      scope: '',
      affected: 0,
      recordVersion: version,
      familyId: home,
      creator: 'author',
      recipient: who,
      asset: asset,
      album: 'a',
      home: 'h',
      name: 'n',
      outgoing: false,
      permissions: 'view,edit',
      approvals: '',
      grants: [
        Grant(key: 'view', revision: view),
        if (!revoked) Grant(key: 'edit', revision: edit),
      ],
    );
    expect(matchesDraft(item(), item()), isTrue);
    for (final next in [
      item(version: 1),
      item(edit: 1),
      item(view: 1),
      item(home: 'x'),
      item(who: 'y'),
      item(asset: 'group'),
      item(revoked: true),
    ]) {
      expect(matchesDraft(item(), next), isFalse);
    }
  });

  test('重授权不复活旧索引、预览和待发，另一动作保留', () {
    ContentRow row(int revision) => ContentRow(
      recordText: "",
      scope: '',
      affected: 0,
      recordVersion: 0,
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
      IdentityRepository.sessionKey: 'mock',
    });
    final keys = ['view', 'share', 'transfer', 'download'];
    final calls = <String>[];
    var offline = false;
    final client = MockClient((r) async {
      if (offline) throw http.ClientException('offline');
      if (r.method == 'GET') {
        calls.add('list');
        return http.Response(
          jsonEncode({
            'trash': [],
            'items': [
              {
                'recordText': '',
                'scope': '',
                'affected': 0,
                'recordVersion': 0,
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
      await t.ensureVisible(find.text(label));
      await t.pumpAndSettle();
      await t.tap(find.text(label));
      await t.pumpAndSettle();
    }

    await tap('春游 · 来自n');
    await tap('使用查看');
    await tap('使用下载');
    await tap('暂存分享');
    await tap('暂存转交');
    expect(find.text('result-view'), findsOneWidget);
    offline = true;
    calls.clear();
    await tap('核权并发送（2）');
    expect(calls, isEmpty);
    expect(find.text('result-view'), findsNothing);
    expect(find.textContaining('授权可能已变'), findsOneWidget);
    expect(find.text('result-download'), findsOneWidget);
    keys.remove('download');
    keys.remove('share');
    offline = false;
    await tap('核权并发送（2）');
    expect(calls, ['list', 'transfer']);
    expect(find.text('result-download'), findsNothing);
    await tap('春游 · 来自n');
    expect(find.text('使用查看'), findsOneWidget);
    expect(find.text('使用分享'), findsNothing);
    offline = true;
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    expect(find.text('result-download'), findsNothing);
    offline = false;
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    await tap('春游 · 来自n');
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

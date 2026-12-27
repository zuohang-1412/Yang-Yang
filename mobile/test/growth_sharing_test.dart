import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/children/presentation/growth_screen.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'family_support.dart';

void main() {
  testWidgets('阅读入口只认原授权，跳过不写，卡片与快捷记录各一次', (t) async {
    FlutterSecureStorage.setMockInitialValues({
      IdentityRepository.sessionKey: 'demo',
    });
    var target = 'family/child/grant';
    final posts = <String>[];
    final client = MockClient((req) async {
      if (req.method == 'POST') {
        posts.add(req.url.path);
        expect(jsonDecode(req.body)['ticket'], 'correct');
        return Response('{"saved":true}', 200);
      }
      return Response.bytes(
        utf8.encode(
          jsonEncode({
            'items': [
              for (final same in [false, true])
                {
                  'home': '111111',
                  'family': '虚构家',
                  'child': '豆豆',
                  'teeth': [],
                  'toothRevision': 0,
                  'viewers': '我',
                  'ticket': same ? 'correct' : 'wrong',
                  'readingTarget': same ? target : 'family/other/grant',
                  'shared': false,
                  'entries': [],
                },
            ],
          }),
        ),
        200,
      );
    });
    addTearDown(client.close);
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
        child: MaterialApp(home: GrowthScreen(readingTarget: target)),
      ),
    );
    await t.pumpAndSettle();
    for (final skip in [true, false]) {
      await tapText(t, '亲子共读');
      await tapText(t, '猜猜下一页');
      await tapText(t, '共读结束');
      expect(posts, isEmpty);
      await tapText(t, skip ? '跳过' : '保存这次共读');
    }
    expect(posts, ['/v1/growth/reading']);
    await tapText(t, '快速记共读');
    await tapText(t, '确认记录');
    expect(posts, ['/v1/growth/reading', '/v1/growth']);
    target = 'family/child/reissued';
    await t.tap(find.byIcon(Icons.refresh));
    await t.pumpAndSettle();
    expect(find.text('亲子共读'), findsNothing);
    expect(find.text('暂无可代记的孩子'), findsOneWidget);
  });

  testWidgets('门诊改期丢回执后只刷新当前日期', (t) async {
    FlutterSecureStorage.setMockInitialValues({
      IdentityRepository.sessionKey: 'demo',
    });
    final posts = <String>[];
    final client = MockClient((req) async {
      if (req.method == 'POST') {
        expect(req.url.path, '/v1/growth/clinic');
        posts.add(req.body);
        throw ClientException('lost');
      }
      return Response.bytes(
        utf8.encode(
          jsonEncode({
            'items': [
              {
                'home': '111111',
                'family': '虚构家',
                'child': '豆豆',
                'teeth': [],
                'toothRevision': 0,
                'viewers': '我',
                'ticket': 'x',
                'shared': true,
                'entries': [],
                'clinicDay': posts.isEmpty ? '2030-01-01' : '2030-01-04',
                'clinicRevision': posts.length + 1,
              },
            ],
          }),
        ),
        200,
      );
    });
    addTearDown(client.close);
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
        child: const MaterialApp(home: GrowthScreen()),
      ),
    );
    await t.pumpAndSettle();

    await tapText(t, '改期');
    await t.enterText(find.byType(TextFormField), '2030-02-29');
    await tapText(t, '保存提醒');
    expect(posts, isEmpty);
    await t.enterText(find.byType(TextFormField), '2030-01-04');
    await tapText(t, '保存提醒');
    expect(find.textContaining('未自动重发'), findsOneWidget);
    await t.tap(find.byIcon(Icons.refresh));
    await t.pumpAndSettle();
    expect(jsonDecode(posts.single)['revision'], 1);
    expect(find.textContaining('2030-01-01'), findsNothing);
    expect(find.textContaining('2030-01-04'), findsOneWidget);
  });

  testWidgets('接种只重试原请求，刷新时已撤回的共享不再列出', (t) async {
    FlutterSecureStorage.setMockInitialValues({
      IdentityRepository.sessionKey: 'demo',
    });
    final posts = <String>[];
    final client = MockClient((req) async {
      if (req.method == 'POST') {
        expect(req.url.path, '/v1/growth/vaccinations');
        posts.add(req.body);
        if (posts.length == 1) throw ClientException('lost');
        return Response.bytes(
          utf8.encode(
            jsonEncode({'previous': '星苗 第 1 剂 · 2025-01-01 · 已撤回门诊'}),
          ),
          200,
        );
      }
      return Response.bytes(
        utf8.encode(
          jsonEncode({
            'items': [
              {
                'home': '111111',
                'family': '虚构家',
                'child': '豆豆',
                'teeth': [],
                'toothRevision': 0,
                'viewers': '我',
                'ticket': 'x',
                'shared': true,
                'entries': [],
              },
            ],
          }),
        ),
        200,
      );
    });
    addTearDown(client.close);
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
        child: const MaterialApp(home: GrowthScreen()),
      ),
    );
    await t.pumpAndSettle();
    expect(find.textContaining('疫苗 A'), findsNothing);
    await tapText(t, '登记疫苗接种');
    final fields = find.byType(TextFormField);
    for (final e in ['星苗', '1', '2025-02-29', '本家门诊'].indexed) {
      await t.enterText(fields.at(e.$1), e.$2);
    }
    await tapText(t, '确认已接种');
    expect(find.textContaining('请核对实际日期'), findsOneWidget);
    expect(posts, isEmpty);
    await t.enterText(fields.at(2), '2025-02-28');
    await tapText(t, '确认已接种');
    await t.tap(find.byIcon(Icons.refresh));
    await t.pumpAndSettle();
    await tapText(t, '重试接种登记');
    expect(posts, hasLength(2));
    expect(posts.last, posts.first);
    expect(find.textContaining('已撤回门诊'), findsNothing);
    expect(find.text('已有接种记录'), findsNothing);
  });

  for (final dental in [false, true]) {
    testWidgets('切家重查，换号关闭${dental ? "牙位图" : "共享确认"}且不发送', (t) async {
      FlutterSecureStorage.setMockInitialValues({
        IdentityRepository.sessionKey: 'demo',
      });
      int reads = 0, writes = 0;
      final client = MockClient((request) async {
        if (request.method != 'GET') writes++;
        reads++;
        return Response.bytes(
          utf8.encode(
            jsonEncode({
              'items': [
                for (final h in ['111111', '222222'])
                  {
                    'home': h,
                    'clinicDay': '2030-01-0${h[0]}',
                    'family': '同名家 · $h',
                    'child': '小满',
                    'teeth': [
                      {'position': 'UL${h[0]}', 'day': '2025-01-0${h[0]}'},
                    ],
                    'toothRevision': 1,
                    'viewers': '我',
                    'shared': true,
                    'ticket': 'x',
                    'entries': [
                      {
                        'activity': 'height',
                        'createdAt': '2026-01-01T00:00:00Z',
                        'fact': '身高 ${h[0]}01 cm',
                        'incoming': false,
                        'targets': [
                          {
                            'family': '乙家',
                            'viewer': '授权人',
                            'active': false,
                            'ticket': 't',
                          },
                        ],
                      },
                    ],
                  },
              ],
            }),
          ),
          200,
          headers: {'content-type': 'application/json'},
        );
      });
      addTearDown(client.close);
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
          child: const MaterialApp(home: GrowthScreen()),
        ),
      );
      await t.pumpAndSettle();
      expect(find.textContaining('101 cm'), findsNothing);
      await tapText(t, '同名家 · 111111');
      expect(find.textContaining('101 cm'), findsOneWidget);
      expect(find.textContaining('2030-01-01'), findsOneWidget);
      if (dental) {
        await tapText(t, '记长牙');
        await tapText(t, '上左1✓');
        expect(find.text('原日期 2025-01-01'), findsOneWidget);
        await tapText(t, '关闭牙位图');
        await tapText(t, '记换牙');
        await tapText(t, '上左1✓');
        await t.enterText(find.byType(TextFormField), '2025-02-01');
        await tapText(t, '保存脱落');
        expect(find.textContaining('乳牙脱落 2025-02-01'), findsOneWidget);
        await tapText(t, '取消');
        expect(writes, 0);
      }
      await tapText(t, '同名家 · 222222');
      expect(find.textContaining('2030-01-01'), findsNothing);
      expect(find.textContaining('2030-01-02'), findsOneWidget);
      expect(find.textContaining('101 cm'), findsNothing);
      expect(find.textContaining('201 cm'), findsOneWidget);
      expect(reads, 3);
      if (dental) {
        await tapText(t, '记长牙');
        expect(find.text('上左1✓'), findsNothing);
        await tapText(t, '上左2✓');
        expect(find.text('原日期 2025-01-02'), findsOneWidget);
        await tapText(t, '更正牙位');
        await tapText(t, '下左5');
        await t.enterText(find.byType(TextFormField), '2025-02-29');
        await tapText(t, '保存更正');
        expect(find.textContaining('日期无效'), findsOneWidget);
      } else {
        await tapText(t, '预览共享给 乙家 · 授权人');
        expect(find.text('确认共享'), findsOneWidget);
      }
      IdentityRepository.sessionRevision.value++;
      await t.pumpAndSettle();
      expect(find.text('确认共享'), findsNothing);
      expect(find.textContaining('201 cm'), findsNothing);
      expect(find.textContaining('2030-01-02'), findsNothing);
      expect(find.textContaining('原日期'), findsNothing);
      expect(writes, 0);
    });
  }
  testWidgets('两名孩子交错登记，丢回执后仅重试原笔', (t) async {
    FlutterSecureStorage.setMockInitialValues({
      IdentityRepository.sessionKey: 'demo',
    });
    final posted = <Map<String, dynamic>>[];
    final client = MockClient((req) async {
      if (req.method == 'POST') {
        posted.add(jsonDecode(req.body) as Map<String, dynamic>);
        if (posted.length == 1) throw ClientException('lost');
        return Response('{"saved":true}', 200);
      }
      return Response.bytes(
        utf8.encode(
          jsonEncode({
            'items': [
              for (final h in ['111111', '222222'])
                {
                  'home': h,
                  'clinicDay': '2030-01-0${h[0]}',
                  'family': '家 · $h',
                  'child': h,
                  'teeth': [],
                  'toothRevision': 0,
                  'viewers': '我',
                  'shared': false,
                  'ticket': h,
                  'entries': [],
                },
            ],
          }),
        ),
        200,
      );
    });
    addTearDown(client.close);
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
        child: const MaterialApp(home: GrowthScreen()),
      ),
    );
    await t.pumpAndSettle();
    for (final h in ['111111', '222222']) {
      await tapText(t, '家 · $h');
      await tapText(t, '登记身高体重');
      final fields = find.byType(TextFormField);
      await t.enterText(fields.at(2), '100.01');
      await tapText(t, '核对单位');
      expect(find.textContaining('至少填一项'), findsOneWidget);
      await t.enterText(fields.at(2), h == '111111' ? '101' : '102');
      await tapText(t, '核对单位');
      final button = find.text('确认记录');
      await t.ensureVisible(button);
      await t.tap(button);
      await t.tap(button, warnIfMissed: false);
      await t.pumpAndSettle();
      if (h == '111111') {
        await t.tap(find.byIcon(Icons.refresh));
        await t.pumpAndSettle();
      }
    }
    await tapText(t, '家 · 111111');
    await tapText(t, t.widget<Text>(find.textContaining('重试原笔')).data!);
    expect(posted.map((v) => v['ticket']), ['111111', '222222', '111111']);
    expect(posted.last, posted.first);
  });
  testWidgets('迟到回包不能复原失权孩子，剩余孩子及家庭须重选', (t) async {
    FlutterSecureStorage.setMockInitialValues({
      IdentityRepository.sessionKey: 'demo',
    });
    var child = '甲', home = '111111';
    Completer<void>? hold;
    final client = MockClient((req) async {
      final snapshot = GrowthCard(
        teeth: const [],
        toothRevision: 0,
        home: home,
        family: '家 · $home',
        child: child,
        viewers: '我',
        shared: false,
        ticket: child,
        entries: [
          GrowthRecord(
            activity: 'measurement',
            createdAt: '2025-02-01T00:00Z',
            fact: '2025-01-01T09:00+08:00 · 手录 · 身高 100 cm · 体重 未记录',
            targets: [],
            incoming: true,
            recorder: '不可泄露',
          ),
        ],
      );
      if (hold != null) await hold.future;
      return Response.bytes(
        utf8.encode(jsonEncode(GrowthList(items: [snapshot]).toJson())),
        200,
        headers: {'content-type': 'application/json'},
      );
    });
    addTearDown(client.close);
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
        child: const MaterialApp(home: GrowthScreen()),
      ),
    );
    await t.pumpAndSettle();
    await tapText(t, '回看测量变化');
    final dot = find.byKey(const ValueKey('cm-0'));
    await t.ensureVisible(dot);
    await t.tap(dot);
    await t.pumpAndSettle();
    expect(find.textContaining('记录人：不可见'), findsOneWidget);
    expect(find.textContaining('不可泄露'), findsNothing);
    Future<void> resume() async {
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await t.pump();
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pump();
    }

    hold = Completer<void>();
    await resume();
    expect(find.text('关闭'), findsNothing);
    child = '乙';
    await resume();
    hold.complete();
    hold = null;
    await t.pumpAndSettle();
    expect(find.text('乙'), findsOneWidget);
    expect(find.textContaining('100 cm'), findsNothing);
    await tapText(t, '乙');
    await tapText(t, '回看测量变化');
    expect(dot, findsOneWidget);
    home = '222222';
    child = '丙';
    await resume();
    await t.pumpAndSettle();
    expect(find.text('家 · 222222'), findsOneWidget);
    expect(find.textContaining('100 cm'), findsNothing);
    expect(dot, findsNothing);
  });
}

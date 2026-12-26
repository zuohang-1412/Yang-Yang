import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/features/medicine.dart';

const _shared = ReceivedMedicine(
  sender: '虚构家人',
  item: MedicineBatch(
    request: '授权引用',
    name: '虚构包装',
    specification: '5片',
    lot: '甲批',
    location: '上层',
    unit: '盒',
    thousandths: 2000,
    expiry: '2020-01-01',
  ),
);

class _Link extends Fake implements Transport {
  bool allowed = true;
  bool offline = false;
  Completer<void>? wait;
  final paths = <String>[];

  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    paths.add(path);
    if (offline) throw const ApiFailure('network');
    final show = path.endsWith('/views') && body?['family'] == '甲家' && allowed;
    final pending = wait;
    wait = null;
    if (pending != null) await pending.future;
    return CabinetBoard(
      code: '0123456789ab',
      sent: [],
      received: [if (show) _shared],
      version: 0,
      enabled: false,
      items: [],
    ).toJson();
  }
}

class _Account extends IdentityRepository {
  _Account(this.client) : super(client, const FlutterSecureStorage());
  final ApiClient client;
  @override
  Future<Map<String, Map<String, String>>> openedMedicine(
    CabinetKey scope,
    int version,
    int revision,
    bool Function() live, {
    bool received = false,
    String? request,
    Map<String, String>? expected,
    Map<String, String>? replacement,
  }) async => {_shared.item.request: {}};
  @override
  Future<T> authenticated<T>(Future<T> Function(ApiClient, String) request) =>
      request(client, '虚构会话');
}

Widget _page(String family) => MedicineScreen(
  FamilyOverview(
    familyId: family,
    name: family,
    rosterVersion: 1,
    members: const [
      FamilyMember(
        profile: Profile(yangyangId: '虚构本人', nickname: '小禾'),
        relation: 'me',
      ),
    ],
    children: const [],
  ),
);

Future<_Link> _open(WidgetTester t, {ValueNotifier<String>? family}) async {
  final link = _Link();
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        identityProvider.overrideWithValue(_Account(ApiClient(link))),
      ],
      child: MaterialApp(
        home: family == null
            ? _page('甲家')
            : ValueListenableBuilder(
                valueListenable: family,
                builder: (_, value, _) => _page(value),
              ),
      ),
    ),
  );
  await t.pumpAndSettle();
  expect(find.textContaining('虚构包装'), findsNothing);
  await t.tap(find.text('单独授权药箱'));
  await t.pumpAndSettle();
  expect(find.textContaining('虚构包装'), findsOneWidget);
  return link;
}

void _cleared() {
  for (final value in ['虚构包装', '甲批', '上层', '2盒', '已过期', '虚构家人', '获准批次中找到']) {
    expect(
      find.textContaining(value, skipOffstage: false),
      findsNothing,
      reason: value,
    );
  }
  expect(find.byType(ReceivedBatches, skipOffstage: false), findsNothing);
}

void main() {
  testWidgets('同名只读批次按授权编号匹配独立检索名，忽略失效索引', (t) async {
    final second = ReceivedMedicine(
      sender: _shared.sender,
      item: MedicineBatch.fromJson({
        ..._shared.item.toJson(),
        'request': '另一授权',
        'lot': '乙批',
      }),
    );
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ReceivedBatches(
              [_shared, second],
              names: const {
                '授权引用': {'英文名': 'Sample', '别名': '小星'},
                '另一授权': {'英文名': 'Sample', '别名': '小月'},
                '失效授权': {'英文名': 'Expired', '别名': '小云'},
              },
              save: (_, _) => fail('检索不写入'),
            ),
          ),
        ),
      ),
    );
    for (final entry in {
      '虚构包装': 2,
      'sAMPLE': 2,
      '小星': 1,
      '小月': 1,
      '小云': 0,
      'Expired': 0,
    }.entries) {
      await t.enterText(find.byType(TextField), entry.key);
      await t.pump();
      expect(find.text('获准批次中找到 ${entry.value} 批'), findsOneWidget);
      if (entry.key == '小星') {
        expect(find.textContaining('批号 甲批'), findsOneWidget);
        expect(find.textContaining('批号 乙批'), findsNothing);
      }
    }
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('只读批次可查药名和批号，不能出库或转授，轮询撤回后清空查询与到期提示', (t) async {
    final link = await _open(t);
    expect(find.textContaining('甲批 · 上层 · 2盒'), findsOneWidget);
    expect(find.textContaining('已过期'), findsOneWidget);
    for (final label in ['登记出库', '确认入库', '授权查看', '撤回查看']) {
      expect(find.textContaining(label, skipOffstage: false), findsNothing);
    }
    for (final entry in {'乙批': 0, '甲批': 1, '虚构包装': 1}.entries) {
      await t.enterText(find.byType(TextField), entry.key);
      await t.pump();
      expect(find.text('获准批次中找到 ${entry.value} 批'), findsOneWidget);
      expect(find.textContaining('已过期'), findsNWidgets(entry.value));
    }
    link.allowed = false;
    await t.pump(const Duration(seconds: 15));
    await t.pumpAndSettle();
    _cleared();
    expect(find.text('暂无获准查看的药品'), findsOneWidget);
    expect(link.paths, [
      '/v1/medicine/check',
      '/v1/medicine/views',
      '/v1/medicine/views',
    ]);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('联网失败清屏，恢复后按最新权限重查', (t) async {
    final link = await _open(t);
    link.offline = true;
    await t.tap(find.text('重新核对授权'));
    await t.pumpAndSettle();
    _cleared();
    link.offline = false;
    link.allowed = false;
    await t.tap(find.text('重新核对'));
    await t.pumpAndSettle();
    _cleared();
    expect(find.text('暂无获准查看的药品'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  for (final action in ['换号', '切家', '退后台再恢复']) {
    testWidgets('$action 后忽略先前会话的迟到授权响应', (t) async {
      final family = ValueNotifier('甲家');
      addTearDown(family.dispose);
      final link = await _open(t, family: family);
      final response = Completer<void>();
      link.wait = response;
      await t.tap(find.text('重新核对授权'));
      await t.pump();
      expect(link.wait, isNull);
      _cleared();
      link.allowed = false;
      if (action == '换号') {
        IdentityRepository.sessionRevision.value++;
      } else if (action == '切家') {
        family.value = '乙家';
      } else {
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        await t.pump();
        _cleared();
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      }
      await t.pump();
      response.complete();
      await t.pumpAndSettle();
      _cleared();
      if (action == '退后台再恢复') {
        expect(find.text('暂无获准查看的药品'), findsOneWidget);
        expect(link.paths.where((p) => p.endsWith('/views')).length, 3);
      }
      if (action == '切家') expect(find.textContaining('乙家'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
    });
  }
}

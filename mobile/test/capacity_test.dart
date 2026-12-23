import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/features/capacity.dart';

class _Repo extends Fake implements IdentityRepository, Transport {
  bool change = false;
  int writes = 0;
  @override
  Future<T> authenticated<T>(
    Future<T> Function(ApiClient, String) request,
  ) async {
    if (change) IdentityRepository.sessionRevision.value++;
    return request(ApiClient(this), 'fixture');
  }

  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (path.endsWith('/pool')) {
      if (method == 'POST') writes++;
      return const PoolView(
        terms: [
          Term(
            version: 'fixture',
            expires: '2030-02-01T00:00:00Z',
            over: 1234,
            cancelled: false,
            extra: 200,
          ),
        ],
        owner: 'A',
        personal: 5000,
        shared: 1234,
        enabled: true,
        remaining: 198766,
        slots: [],
        bills: [
          Bill(
            key: 'k',
            version: 'v',
            label: '禾乙',
            sender: true,
            status: 'ready',
            effective: '2030-01-02T00:00:00Z',
            expires: '2030-02-01T00:00:00Z',
            months: 1,
            cents: 900,
            payer: 'A',
          ),
        ],
      ).toJson();
    }
    if (method == 'POST') {
      writes++;
      if (fail) throw const ApiFailure('network');
    }
    return CapacityState(
      owner: 'A',
      receipt: 'peer',
      number: change ? 0 : count,
      extra: 50,
      months: 1,
      cents: 300,
      expires: '2030-02-01T00:00:00Z',
      graceEnd: '2030-05-02T00:00:00Z',
      active: count > 0,
    ).toJson();
  }

  bool fail = false;
  int count = 0;
  CapacityRequest? saved;
  @override
  Future<CapacityRequest?> pendingCapacity(String owner) async => saved;
  @override
  Future<void> saveCapacity(String owner, CapacityRequest? order) async {
    saved = order;
  }
}

void main() {
  testWidgets('退订确认时切换账号，隐藏报价且不发送', (t) async {
    final repo = _Repo();
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: FamilySpace(repo, 'A', () {})),
        ),
      ),
    );
    for (final label in ['家庭共享空间', '退订模拟套餐']) {
      await t.ensureVisible(find.text(label));
      await t.tap(find.text(label));
      await t.pumpAndSettle();
    }
    expect(find.textContaining('预计本人超额 1234 字节'), findsOneWidget);
    IdentityRepository.sessionRevision.value++;
    await t.pumpAndSettle();
    expect(find.text('确认退订'), findsNothing);
    expect(find.textContaining('预计本人超额 1234 字节'), findsNothing);
    expect(repo.writes, 0);
  });
  testWidgets('交接确认时切换账号，隐藏报价且不发送', (t) async {
    final repo = _Repo();
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: FamilySpace(repo, 'A', () {})),
        ),
      ),
    );
    for (final label in ['家庭共享空间', '转移付费人']) {
      await t.ensureVisible(find.text(label));
      await t.tap(find.text(label));
      await t.pumpAndSettle();
    }
    expect(find.textContaining('不自动续费'), findsOneWidget);
    IdentityRepository.sessionRevision.value++;
    await t.pumpAndSettle();
    expect(find.text('确认发出'), findsNothing);
    expect(find.textContaining('不自动续费'), findsNothing);
    expect(repo.writes, 0);
  });
  testWidgets('换号期间的共享用量不进入新会话', (t) async {
    final repo = _Repo()..change = true;
    var refreshes = 0;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(body: FamilySpace(repo, 'A', () => refreshes++)),
      ),
    );
    await t.tap(find.text('家庭共享空间'));
    await t.pumpAndSettle();
    expect(find.textContaining('1234'), findsNothing);
    expect(refreshes, 0);
  });
  testWidgets('失败查无原单，重试沿用相同回执', (t) async {
    final repo = _Repo()..fail = true;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: CapacityPanel(repo, 'A', () {})),
        ),
      ),
    );
    Future<void> hit(String text) async {
      final f = find.text(text);
      await t.ensureVisible(f);
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await hit('自愿扩容 · 模拟账单');
    await hit('暂估 +50 GB · 年付 · 虚构 ¥30');
    await hit('确认模拟购买');
    final original = repo.saved!;
    expect(find.text('重试原单'), findsNothing);
    await hit('查原单');
    await hit('重试原单');
    expect(repo.writes, 2);
    expect(repo.saved!.toJson(), original.toJson());
  });
  for (final change in [true, false]) {
    testWidgets('发送前换号或另一设备先确认 change=$change', (t) async {
      final repo = _Repo();
      final initial = IdentityRepository.sessionRevision.value;
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ValueListenableBuilder(
                valueListenable: IdentityRepository.sessionRevision,
                builder: (_, value, child) => value == initial
                    ? CapacityPanel(repo, 'A', () {})
                    : const SizedBox.shrink(),
              ),
            ),
          ),
        ),
      );
      Future<void> hit(String text) async {
        final f = find.text(text);
        await t.ensureVisible(f);
        await t.tap(f);
        await t.pumpAndSettle();
      }

      await hit('自愿扩容 · 模拟账单');
      await hit('暂估 +50 GB · 月付 · 虚构 ¥3');
      repo.change = change;
      repo.count = 1;
      await hit('确认模拟购买');
      expect(repo.writes, change ? 0 : 1);
      expect(find.text('确认模拟购买'), findsNothing);
      if (!change) {
        expect(find.textContaining('当前为其他订单'), findsOneWidget);
        IdentityRepository.sessionRevision.value++;
        await t.pumpAndSettle();
        expect(find.textContaining('生效中'), findsNothing);
      }
    });
  }
}

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/features/parent_assistance.dart';

class _Link extends Transport {
  int now = 9;
  String target = 'original';
  Completer<void>? hold;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (path == '/v1/spaces') {
      return const LocalFamilies(
        items: [
          LocalFamily(familyId: 'home', member: 'me', name: '原家', names: '豆豆'),
        ],
      ).toJson();
    }
    expect(body?['action'], 'list');
    final snapshot = now;
    if (hold != null) await hold!.future;
    return AssistanceBoard(
      now: snapshot,
      children: [Helper(ref: target, name: '豆豆')],
      items: const [
        Arrangement(
          ref: 'a',
          name: '小禾',
          outgoing: false,
          state: 'accepted',
          kind: '复诊',
          place: '门诊大厅',
          start: 10,
          end: 12,
        ),
        Arrangement(
          ref: 'b',
          name: '阿远',
          outgoing: false,
          state: 'pending',
          kind: '采购',
          place: '超市入口',
          start: 9,
          end: 20,
        ),
      ],
    ).toJson();
  }
}

void main() {
  test('一分钟时段结束即失效，开始时间容差不能延长终点', () {
    const draft = AssistanceRequest(
      family: 'home',
      action: 'invite',
      start: 100,
      end: 160,
    );
    expect(assistanceExpired(draft, 159), isFalse);
    expect(assistanceExpired(draft, 160), isTrue);
    expect(assistanceExpired(draft, 161), isTrue);
    const long = AssistanceRequest(
      family: 'home',
      action: 'invite',
      start: 100,
      end: 900,
    );
    expect(assistanceExpired(long, 401), isTrue);
  });
  for (final change in [
    IdentityRepository.receiptScope,
    IdentityRepository.sessionRevision,
  ]) {
    testWidgets(
      '草稿在换绑或 ${change == IdentityRepository.receiptScope ? "切家" : "换号"} 后失效',
      (t) async {
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        FlutterSecureStorage.setMockInitialValues({
          IdentityRepository.sessionKey: 'demo',
        });
        final link = _Link()..now = 8;
        addTearDown(link.close);
        final repo = IdentityRepository(
          ApiClient(link),
          const FlutterSecureStorage(),
        );
        await t.pumpWidget(
          ProviderScope(
            overrides: [identityProvider.overrideWithValue(repo)],
            child: const MaterialApp(
              home: Scaffold(body: AssistanceButton(family: 'home')),
            ),
          ),
        );
        Future<void> tap(String name) async {
          final f = find.text(name);
          await t.ensureVisible(f);
          await t.pumpAndSettle();
          await t.tap(f);
          await t.pumpAndSettle();
        }

        await tap('协助父母');
        await tap('豆豆');
        await tap('预览邀请');
        expect(find.text('确认邀请一次'), findsOneWidget);
        link.target = 'replacement';
        await t.pump(const Duration(seconds: 2));
        await t.pumpAndSettle();
        expect(find.text('确认邀请一次'), findsNothing);
        await tap('豆豆');
        await tap('预览邀请');
        change.value++;
        await t.pumpAndSettle();
        expect(find.text('确认邀请一次'), findsNothing);
        await t.pumpWidget(const SizedBox());
      },
    );
    testWidgets(
      '提醒按时段清空，${change == IdentityRepository.receiptScope ? "切家" : "换号"}后忽略旧响应',
      (t) async {
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        FlutterSecureStorage.setMockInitialValues({
          IdentityRepository.sessionKey: 'demo',
        });
        final link = _Link();
        addTearDown(link.close);
        final repo = IdentityRepository(
          ApiClient(link),
          const FlutterSecureStorage(),
        );
        await t.pumpWidget(
          ProviderScope(
            overrides: [identityProvider.overrideWithValue(repo)],
            child: const MaterialApp(home: Scaffold(body: AssistanceButton())),
          ),
        );
        await t.tap(find.text('协助提醒'));
        await t.pumpAndSettle();
        expect(find.text('暂无协助安排'), findsOneWidget);
        link.now = 11;
        await t.pump(const Duration(seconds: 2));
        await t.pumpAndSettle();
        expect(find.textContaining('门诊大厅'), findsOneWidget);
        expect(find.textContaining('超市入口'), findsNothing);
        link.hold = Completer<void>();
        await t.pump(const Duration(seconds: 1));
        expect(find.textContaining('门诊大厅'), findsNothing);
        await t.pump(const Duration(seconds: 1));
        change.value++;
        link.hold!.complete();
        await t.pumpAndSettle();
        expect(find.textContaining('门诊大厅'), findsNothing);
        await t.pumpWidget(const SizedBox());
      },
    );
  }
}

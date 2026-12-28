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
      children: [],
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
  for (final change in [
    IdentityRepository.receiptScope,
    IdentityRepository.sessionRevision,
  ]) {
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

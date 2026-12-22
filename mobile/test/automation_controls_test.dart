import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/features/reminders.dart';

class _Quota extends Transport {
  final reply = Completer<Map<String, dynamic>>();
  int requests = 0;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (!path.endsWith('/quota/usage')) throw StateError('offline');
    requests++;
    return reply.future;
  }
}

class _Repo extends IdentityRepository {
  _Repo(ApiClient api) : super(api, vault);
  @override
  Future<String?> diaryOwner() async => 'fixture';
}

void main() {
  for (final stop in ['暂停', '到期', '失权', '有效']) {
    testWidgets('容量回调 · $stop', (t) async {
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      const key = 'reminders.v1.fixture';
      FlutterSecureStorage.setMockInitialValues({
        IdentityRepository.sessionKey: 'test',
        key: jsonEncode({
          'rules': List.generate(3, (_) => ReminderRule()),
          'conditions': [2],
          'seen': [],
          'ends': {'2': '20280229'},
        }),
      });
      draftClock = () => DateTime(2028, 2, 29, 23, 59);
      addTearDown(() => draftClock = DateTime.now);
      final transport = _Quota();
      addTearDown(transport.close);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ReminderBell('fixture', _Repo(ApiClient(transport))),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(transport.requests, 1);
      await t.tap(find.byTooltip('提醒与免打扰'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('条件草稿'));
      await t.pumpAndSettle();
      if (stop == '暂停') {
        await t.tap(find.byType(Switch).last);
        await t.pumpAndSettle();
      }
      if (stop == '到期') draftClock = () => DateTime(2028, 3, 1);
      transport.reply.complete({
        'created': true,
        'files': [],
        'owner': stop == '失权' ? 'other' : 'fixture',
        'usedBytes': 91,
        'limitBytes': 100,
        'checkSpace': false,
        'migrateFiles': false,
        'accepted': true,
      });
      await t.pumpAndSettle();
      expect(find.text('待确认'), stop == '有效' ? findsOneWidget : findsNothing);
      if (stop == '暂停') {
        final state = jsonDecode((await vault.read(key: key))!);
        expect(state['checked']['2'], 'low');
        expect(state['conditions'], isEmpty);
      }
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
    });
  }
}

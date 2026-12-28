import 'dart:async';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/family/presentation/questions.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Service extends Transport {
  String day = '2026-12-29', mine = '', peer = '';
  bool allowed = true, skipped = false;
  Completer<void>? delay;
  final writes = <String>[];
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (!allowed) throw const ApiFailure('partner_unavailable');
    if (path.endsWith('/spaces')) {
      return {
        'items': [
          {'familyId': 'home', 'member': 'self', 'name': '家', 'names': '我和雨'},
        ],
      };
    }
    if (path.endsWith('/wedding')) {
      return {
        'familyId': 'home',
        'relation': 'pair',
        'revision': 0,
        'partnerId': 'peer',
        'partnerRef': 'other',
        'rosterVersion': 1,
        'label': '雨',
        'status': 'empty',
        'myDay': '',
      };
    }
    if (path.endsWith('/choose')) {
      writes.add(body!['action'] as String);
      mine = body['answer'] as String;
      skipped = mine.isEmpty;
      return {'saved': true};
    }
    final snapshot = {
      'day': day,
      'relation': 'pair',
      'prompt': '一起去哪儿？',
      'mine': mine,
      'peer': mine.isEmpty ? '' : peer,
      'skipped': skipped,
    };
    final pending = delay;
    delay = null;
    if (pending != null) await pending.future;
    return snapshot;
  }
}

void main() {
  Future<_Service> open(WidgetTester t, {bool answered = false}) async {
    FlutterSecureStorage.setMockInitialValues({
      IdentityRepository.sessionKey: 'test',
    });
    final service = _Service();
    if (answered) {
      service.mine = '虚构草地';
      service.peer = '虚构海边';
    }
    addTearDown(service.close);
    await t.pumpWidget(
      MaterialApp(
        home: QuestionsPage(
          'home',
          const Profile(yangyangId: 'peer', nickname: '雨'),
          IdentityRepository(ApiClient(service), const FlutterSecureStorage()),
        ),
      ),
    );
    await t.pumpAndSettle();
    return service;
  }

  for (final withdrawing in [false, true]) {
    testWidgets('自动刷新在途仍能确认${withdrawing ? "撤回" : "提交"}，迟到快照无效', (t) async {
      final service = await open(t, answered: withdrawing);
      if (!withdrawing) await t.enterText(find.byType(TextField), '虚构山林');
      await t.tap(find.text(withdrawing ? '撤回并跳过今天' : '自愿提交'));
      await t.pumpAndSettle();
      final pending = service.delay = Completer<void>();
      await t.pump(const Duration(seconds: 5));
      expect(service.delay, isNull);
      await t.tap(find.text(withdrawing ? '确认跳过' : '确认提交'));
      await t.pumpAndSettle();
      expect(service.writes, [withdrawing ? 'skip' : 'answer']);
      pending.complete();
      await t.pumpAndSettle();
      expect(find.text(withdrawing ? '今天已跳过' : '虚构山林'), findsOneWidget);
      expect(find.text('虚构海边'), findsNothing);
      await t.pumpWidget(const SizedBox());
    });
  }
  for (final event in ['跨日', '撤权', '换号', '后台']) {
    testWidgets('弹窗中$event，旧确认无效', (t) async {
      final service = await open(t, answered: true);
      await t.tap(find.text('撤回并跳过今天'));
      await t.pumpAndSettle();
      if (event == '跨日') {
        service.day = '2026-12-30';
        service.mine = '';
      }
      if (event == '撤权') service.allowed = false;
      if (event == '换号') IdentityRepository.sessionRevision.value++;
      if (event == '后台') {
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        await t.pump();
        expect(find.text('虚构海边'), findsNothing);
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      }
      await t.pump(const Duration(seconds: 5));
      await t.pumpAndSettle();
      expect(find.text('虚构海边'), findsNothing);
      await t.tap(find.text('确认跳过'));
      await t.pumpAndSettle();
      expect(service.writes, isEmpty);
      await t.pumpWidget(const SizedBox());
      if (event == '后台') {
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      }
    });
  }
}

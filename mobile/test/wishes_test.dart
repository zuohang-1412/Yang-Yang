import 'dart:async';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/family/presentation/wishes.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Service extends Transport {
  bool accepted = false;
  bool allowed = true;
  Completer<void>? delay;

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

    if (body!['action'] == 'accept') {
      expect(body['day'], '2026-12-29');
      expect(body['revision'], 1);
      accepted = true;
    }
    final result = {
      'day': '2026-12-29',
      'items': [
        {
          'ref': 'wish',
          'title': '虚构山林',
          'planned': accepted ? '2026-12-29' : '',
          'proposed': accepted ? '' : '2026-12-29',
          'done': '',
          'story': '',
          'revision': accepted ? 2 : 1,
          'privateRevision': 0,
          'mine': false,
        },
      ],
    };
    final waiting = delay;
    delay = null;
    if (waiting != null) await waiting.future;
    return result;
  }
}

void main() {
  Future<_Service> open(WidgetTester t, {bool calendar = false}) async {
    FlutterSecureStorage.setMockInitialValues({
      IdentityRepository.sessionKey: 'test',
    });
    final service = _Service();
    addTearDown(service.close);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WishesPage(
            IdentityRepository(
              ApiClient(service),
              const FlutterSecureStorage(),
            ),
            family: 'home',
            range: calendar
                ? (DateTime(2026, 12, 29), DateTime(2026, 12, 30))
                : null,
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    return service;
  }

  testWidgets('收到提议，确认后才能标记实现', (t) async {
    await open(t);
    expect(find.text('拒绝提议'), findsOneWidget);
    expect(find.text('标记今天实现'), findsNothing);
    await t.tap(find.text('确认约会'));
    await t.pumpAndSettle();
    expect(find.text('标记今天实现'), findsOneWidget);
    expect(find.text('取消约会'), findsOneWidget);
    await t.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('日历排除未确认提议，撤权清除约会', (t) async {
    final service = await open(t, calendar: true);
    expect(find.text('约会 · 虚构山林'), findsNothing);
    service.accepted = true;
    await t.pump(const Duration(seconds: 6));
    await t.pumpAndSettle();
    expect(find.text('约会 · 虚构山林'), findsOneWidget);
    service.allowed = false;
    await t.pump(const Duration(seconds: 6));
    await t.pumpAndSettle();
    expect(find.text('约会 · 虚构山林'), findsNothing);
    await t.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('迟到读取期间撤权，确认复读拒绝显示', (t) async {
    final service = await open(t);
    final gate = Completer<void>();
    service.delay = gate;
    await t.tap(find.text('刷新心愿'));
    await t.pump();
    service.allowed = false;
    gate.complete();
    await t.pumpAndSettle();
    expect(find.text('虚构山林'), findsNothing);
    await t.pumpWidget(const SizedBox.shrink());
  });
}

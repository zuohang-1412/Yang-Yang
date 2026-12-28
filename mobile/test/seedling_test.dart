import 'dart:async';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/family/presentation/seedling.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Service extends Transport {
  String? failure;

  Completer<void>? delay;

  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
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

    if (failure != null) throw ApiFailure(failure!);
    final result = {
      'relation': 'pair',
      'revision': 1,
      'selected': '',
      'options': [],
      'different': false,
      'earned': true,
      'decorated': true,
    };
    final hold = delay;
    delay = null;
    if (hold != null) await hold.future;
    return result;
  }
}

void main() {
  late IdentityRepository repo;
  late _Service api;
  Future<void> open(WidgetTester t) async {
    FlutterSecureStorage.setMockInitialValues({
      IdentityRepository.sessionKey: 'test',
    });
    api = _Service();
    addTearDown(api.close);
    repo = IdentityRepository(ApiClient(api), const FlutterSecureStorage());
    await t.pumpWidget(
      MaterialApp(
        home: SeedlingPage(
          'home',
          const Profile(yangyangId: 'peer', nickname: '雨'),
          repo,
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('新芽纪念贴纸'), findsOneWidget);
  }

  testWidgets('同一位置发生冲突时明确提示未保存', (t) async {
    await open(t);
    expect(find.bySemanticsLabel('两人共享的山间小径，右上角贴着双叶新芽'), findsOneWidget);
    api.failure = 'seedling_changed';
    await t.tap(find.text('取下贴纸'));
    await t.pumpAndSettle();
    expect(find.textContaining('本次更改未保存'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });
  for (final reason in ['换号', '撤权', '断网']) {
    testWidgets('迟到的共同封面不可恢复 · $reason', (t) async {
      await open(t);
      final delayed = Completer<void>();
      api.delay = delayed;
      await t.tap(find.text('刷新小苗'));
      await t.pumpAndSettle();
      if (reason == '换号') {
        IdentityRepository.sessionRevision.value++;
      } else {
        api.failure = reason == '撤权' ? 'partner_unavailable' : 'network';
      }
      delayed.complete();
      await t.pumpAndSettle();
      expect(find.text('新芽纪念贴纸'), findsNothing);
      await t.pumpWidget(const SizedBox());
    });
  }
}

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/anniversary.dart';
import 'package:yangyang/features/family/presentation/wedding.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Service extends Transport {
  String relation = 'first';
  Map<String, dynamic>? submitted;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (path.endsWith('/confirm')) submitted = body;
    return {
      'familyId': 'home',
      'relation': relation,
      'revision': 0,
      'partnerId': 'peer',
      'partnerRef': 'member',
      'rosterVersion': 1,
      'label': '我的备注',
      'status': submitted == null ? 'requested' : 'confirmed',
      'myDay': submitted?['day'] ?? '',
    };
  }
}

void main() {
  testWidgets('共同日期不读取或写回私人日子，重建关系不沿用确认', (t) async {
    final key = 'anniversary.${sha256.convert(utf8.encode("owner"))}.personal';
    final snapshot = jsonEncode({
      '相识': '2010-01-01',
      '领证': '2019-01-01',
      'lead.领证': '7',
      'extra': [const SpecialDay('other', '领证日', '2021-03-04', 3).toJson()],
      'seen': ['old'],
      'past': {
        'old.领证': {'kind': '领证', 'date': '2009-01-01', 'hidden': true},
      },
    });
    FlutterSecureStorage.setMockInitialValues({
      IdentityRepository.sessionKey: 'test',
      key: snapshot,
    });
    const vault = FlutterSecureStorage();
    final service = _Service();
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          identityProvider.overrideWithValue(
            IdentityRepository(ApiClient(service), vault),
          ),
        ],
        child: const MaterialApp(
          home: WeddingPage(
            'home',
            Profile(yangyangId: 'peer', nickname: '虚构雨'),
            1,
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('2019-01-01'), findsNothing);
    await t.enterText(find.byType(TextField).first, '2020-01-02');
    await t.tap(find.text('确认我的日期'));
    await t.pumpAndSettle();
    expect(service.submitted, {
      'familyId': 'home',
      'relation': 'first',
      'revision': 0,
      'day': '2020-01-02',
    });
    expect(find.textContaining('双方已确认'), findsOneWidget);
    expect(await vault.read(key: key), snapshot);
    service.relation = 'second';
    await t.tap(find.text('刷新确认状态'));
    await t.pumpAndSettle();
    expect(find.textContaining('请重新进入'), findsOneWidget);
    expect(find.textContaining('虚构雨'), findsNothing);
    expect(find.text('我的备注'), findsNothing);
  });
}

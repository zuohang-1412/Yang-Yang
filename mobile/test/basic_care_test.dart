import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/care/presentation/basic_care.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'family_support.dart';

void main() {
  late bool enabled;
  late List<Map<String, dynamic>> mutations;
  Future<void> open(WidgetTester t) async {
    enabled = true;
    mutations = [];
    FlutterSecureStorage.setMockInitialValues({
      IdentityRepository.sessionKey: 'qa',
    });
    final http = MockClient((request) async {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      expect(body['familyId'], 'family');
      expect(body['ref'], 'child');
      expect(body['elder'], false);
      if (request.url.path != '/v1/basic-care') {
        mutations.add(body);
        if (body.containsKey('enabled')) enabled = body['enabled'] as bool;
      }
      return Response.bytes(
        utf8.encode(
          jsonEncode({
            'child': '豆豆',
            'enabled': true,
            'revision': enabled ? 0 : 1,
            'links': [
              {
                'relationId': 'tie',
                'role': 'maternal_grandmother',
                'tail': '123456',
                'name': '云姨',
                'enabled': enabled,
                'revision': enabled ? 0 : 1,
              },
            ],
            'items': [
              if (enabled)
                {
                  'id': 'r',
                  'author': '阿远',
                  'mine': false,
                  'category': 'bowel',
                  'note': '上午一次',
                  'version': '1',
                  'quantity': 0.0,
                  'unit': '',
                  'occurred': '2026-12-29T00:00:00Z',
                },
            ],
          }),
        ),
        200,
      );
    });
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          identityProvider.overrideWith(
            (ref) => IdentityRepository(
              ApiClient(Transport(http)),
              const FlutterSecureStorage(),
            ),
          ),
        ],
        child: MaterialApp(
          home: CarePermissionsPage(
            scope: BasicCareScope(
              familyId: 'family',
              ref: 'child',
              elder: false,
            ),
            name: '豆豆',
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  testWidgets('家长按孩子和长辈确认开关，取消无提交', (t) async {
    await open(t);
    expect(find.text('长辈照护权限'), findsOneWidget);
    expect(find.byTooltip('刷新长辈照护权限'), findsOneWidget);
    expect(find.text('照护权限'), findsNothing);
    for (final title in ['记一笔', '排便', '照护记录', '上午一次']) {
      expect(find.textContaining(title), findsNothing);
    }
    await tapText(t, '云姨 · 姥姥');
    await tapText(t, '取消');
    expect(mutations, isEmpty);
    await tapText(t, '云姨 · 姥姥');
    await tapText(t, '确认关闭');
    expect(mutations.single['relationId'], 'tie');
    expect(mutations.single['enabled'], false);
    expect(find.textContaining('已关闭'), findsOneWidget);
    await tapText(t, '云姨 · 姥姥');
    await tapText(t, '确认恢复');
    expect(mutations.last['enabled'], true);
    expect(mutations.last['revision'], 1);
    await t.pumpWidget(const SizedBox());
  });
}

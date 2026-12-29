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
  Future<void> open(WidgetTester t, bool elder) async {
    enabled = true;
    mutations = [];
    FlutterSecureStorage.setMockInitialValues({
      IdentityRepository.sessionKey: 'qa',
    });
    final http = MockClient((request) async {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      expect(body['familyId'], 'family');
      expect(body['ref'], elder ? 'tie' : 'child');
      expect(body['elder'], elder);
      if (request.url.path != '/v1/basic-care') {
        mutations.add(body);
        if (body.containsKey('enabled')) enabled = body['enabled'] as bool;
      }
      return Response.bytes(
        utf8.encode(
          jsonEncode({
            'child': '豆豆',
            'enabled': !elder || enabled,
            'revision': enabled ? 0 : 1,
            'links': [
              if (!elder)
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
          home: BasicCarePage(
            scope: BasicCareScope(
              familyId: 'family',
              ref: elder ? 'tie' : 'child',
              elder: elder,
            ),
            name: '豆豆',
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  testWidgets('家长按孩子和长辈确认开关，取消无提交', (t) async {
    await open(t, false);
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
  testWidgets('长辈不能修改他人记录，关闭权限后收起已打开的输入框和记录', (t) async {
    await open(t, true);
    expect(find.textContaining('上午一次'), findsOneWidget);
    for (final text in ['修改', '删除', '长辈照护']) {
      expect(find.text(text), findsNothing);
    }
    await tapText(t, '排便');
    await t.enterText(find.byType(TextField), '待提交');
    enabled = false;
    await t.pump(const Duration(seconds: 6));
    await t.pumpAndSettle();
    expect(find.textContaining('家长已关闭'), findsOneWidget);
    expect(find.textContaining('上午一次'), findsNothing);
    expect(find.text('保存记录'), findsNothing);
    expect(mutations, isEmpty);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets('饮食记录由服务端署名，错误数量不发送', (t) async {
    await open(t, true);
    await tapText(t, '饮食');
    await tapText(t, '保存记录');
    expect(mutations, isEmpty);
    await t.enterText(find.byType(TextField).first, '90');
    await tapText(t, '保存记录');
    expect(mutations.single['quantity'], 90);
    expect(mutations.single['unit'], '毫升');
    expect(mutations.single.containsKey('author'), false);
    await t.pumpWidget(const SizedBox());
  });
}

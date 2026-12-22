import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/children/presentation/growth_screen.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'family_support.dart';

void main() {
  testWidgets('切家重查，换号关闭确认且不发送', (t) async {
    FlutterSecureStorage.setMockInitialValues({
      IdentityRepository.sessionKey: 'demo',
    });
    int reads = 0, writes = 0;
    final client = MockClient((request) async {
      if (request.method != 'GET') writes++;
      reads++;
      return Response.bytes(
        utf8.encode(
          jsonEncode({
            'items': [
              for (final h in ['111111', '222222'])
                {
                  'home': h,
                  'family': '同名家 · $h',
                  'child': '小满',
                  'viewers': '我',
                  'shared': true,
                  'ticket': 'x',
                  'entries': [
                    {
                      'activity': 'height',
                      'createdAt': '2026-01-01T00:00:00Z',
                      'fact': '身高 ${h[0]}01 cm',
                      'incoming': false,
                      'targets': [
                        {
                          'family': '乙家',
                          'viewer': '授权人',
                          'active': false,
                          'ticket': 't',
                        },
                      ],
                    },
                  ],
                },
            ],
          }),
        ),
        200,
        headers: {'content-type': 'application/json'},
      );
    });
    addTearDown(client.close);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          identityProvider.overrideWithValue(
            IdentityRepository(
              ApiClient(Transport(client)),
              const FlutterSecureStorage(),
            ),
          ),
        ],
        child: const MaterialApp(home: GrowthScreen()),
      ),
    );
    await t.pumpAndSettle();
    expect(find.textContaining('101 cm'), findsNothing);
    await tapText(t, '同名家 · 111111');
    expect(find.textContaining('101 cm'), findsOneWidget);
    await tapText(t, '同名家 · 222222');
    expect(find.textContaining('101 cm'), findsNothing);
    expect(find.textContaining('201 cm'), findsOneWidget);
    expect(reads, 3);
    await tapText(t, '预览共享给 乙家 · 授权人');
    expect(find.text('确认共享'), findsOneWidget);
    IdentityRepository.sessionRevision.value++;
    await t.pumpAndSettle();
    expect(find.text('确认共享'), findsNothing);
    expect(find.textContaining('201 cm'), findsNothing);
    expect(writes, 0);
  });
}

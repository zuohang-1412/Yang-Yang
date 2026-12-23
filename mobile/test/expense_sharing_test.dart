import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/expenses.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Delayed extends Fake implements Transport {
  final lateReply = Completer<Map<String, dynamic>>();
  final data = {
    'received': [
      {'receipt': 'example', 'sender': '小禾', 'cents': 3456},
    ],
  };
  bool revoked = false;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (path == '/v1/expenses/received') return lateReply.future;
    if (method == 'POST') throw const ApiFailure('network');
    return {
      'books': [],
      'recipients': [],
      'shares': [],
      'received': revoked ? [] : data['received'],
    };
  }
}

void main() {
  for (final switchAccount in [false, true]) {
    testWidgets('待重试和代购遮挡，${switchAccount ? "换号" : "刷新撤回"}后迟到响应失效', (t) async {
      FlutterSecureStorage.setMockInitialValues({
        IdentityRepository.sessionKey: 'token',
        IdentityRepository.bindingKey:
            '${sha256.convert(utf8.encode("token"))}:owner',
      });
      final server = _Delayed();
      final repo = IdentityRepository(
        ApiClient(server),
        const FlutterSecureStorage(),
      );
      await expectLater(
        repo.saveExpense(
          'owner',
          const ExpenseInput(
            label: '测试',
            cents: 7890,
            relation: 'r',
            operation: 'o',
            author: 'a',
            ownPaid: 7890,
            peerPaid: 0,
            beneficiary: 'peer',
            uses: [ExpenseUse(label: '用途', cents: 7890)],
          ),
        ),
        throwsA(isA<ApiFailure>()),
      );
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: Expenses(repo: repo, owner: 'owner'),
            ),
          ),
        ),
      );
      Future<void> tap(String label) async {
        await t.tap(find.text(label));
        await t.pumpAndSettle();
      }

      await tap('登记家庭消费');
      expect(find.textContaining('78.90'), findsOneWidget);
      expect(find.textContaining('34.56'), findsOneWidget);
      await tap('遮挡金额');
      final amounts = RegExp(r'78\.90|34\.56');
      expect(find.textContaining(amounts), findsNothing);
      expect(find.bySemanticsLabel(amounts), findsNothing);
      await tap('遮挡金额');
      await t.pump(const Duration(seconds: 8));
      if (switchAccount) {
        IdentityRepository.sessionRevision.value++;
      } else {
        server.revoked = true;
        await tap('刷新账本');
      }
      server.lateReply.complete(server.data);
      await t.pumpAndSettle();
      expect(find.textContaining('34.56'), findsNothing);
      expect(find.bySemanticsLabel(RegExp(r'34\.56')), findsNothing);
    });
  }
}

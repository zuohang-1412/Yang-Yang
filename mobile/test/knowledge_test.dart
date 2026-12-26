import 'dart:async';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/knowledge.dart';

void main() {
  test('目录限定版本、地区、原始地址和时间窗', () {
    final now = DateTime.utc(2026, 12, 26);
    expect(verified(indexEdition, indexUrl, 'active', now), true);
    expect(verified('old', indexUrl, 'active', now), false);
    expect(verified(indexEdition, '', 'active', now), false);
    expect(verified(indexEdition, indexUrl, 'withdrawn', now), false);
    expect(
      verified(indexEdition, indexUrl, 'active', DateTime.utc(2027, 1, 26)),
      false,
    );
    expect(
      verified(indexEdition, indexUrl, 'active', DateTime.utc(2026, 12, 25)),
      false,
    );
  });

  testWidgets('旧请求和跨页撤回交错，重开不恢复建议', (t) async {
    FlutterSecureStorage.setMockInitialValues({});
    final link = Pending();
    Future<void> open() async {
      await t.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          home: KnowledgePage(
            transport: link,
            clock: () => DateTime.utc(2026, 12, 28),
          ),
        ),
      );
      await t.pumpAndSettle();
    }

    await open();
    await t.tap(find.text('重新核对'));
    await t.pump();
    await open();
    link.reply(2, 'active');
    await t.pumpAndSettle();
    expect(find.textContaining('建议按产品'), findsOneWidget);
    link.reply(1, 'withdrawn');
    await t.pumpAndSettle();
    link.reply(0, 'active');
    await t.pumpAndSettle();
    expect(find.textContaining('已撤回'), findsOneWidget);
    await open();
    expect(find.textContaining('建议按产品'), findsNothing);
    expect(
      (await const FlutterSecureStorage().readAll()).values,
      contains('1'),
    );
  });
}

class Pending extends Transport {
  final calls = <Completer<Map<String, dynamic>>>[];
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) {
    final result = Completer<Map<String, dynamic>>();
    calls.add(result);
    return result.future;
  }

  void reply(int i, String status) => calls[i].complete({
    'source': indexUrl,
    'edition': indexEdition,
    'status': status,
  });
}

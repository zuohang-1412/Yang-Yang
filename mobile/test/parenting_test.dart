import 'package:yangyang/api/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/parenting.dart';

class Directory extends Transport {
  bool removed = false;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async => {
    'edition': 'CDC-20240515-1',
    'stages': removed ? '婴儿' : '新生儿,婴儿',
  };
}

void main() {
  for (final expire in [true, false]) {
    testWidgets(expire ? '展开中到期清除检索和推荐' : '轮询撤下已展开的推荐', (t) async {
      final directory = Directory();
      await t.pumpWidget(
        MaterialApp(
          home: Parenting(
            transport: directory,
            clock: () => DateTime.utc(2027, 1, 30, 23, 59, expire ? 58 : 0),
          ),
        ),
      );
      await t.pump();
      if (expire) {
        await t.enterText(find.byType(TextField), '睡眠');
        await t.pump();
      }
      await t.tap(find.textContaining('14–17'));
      await t.pumpAndSettle();
      expect(find.textContaining('CDC'), findsOneWidget);
      directory.removed = !expire;
      await t.pump(Duration(seconds: expire ? 2 : 16));
      await t.pump();
      expect(find.textContaining('CDC'), findsNothing);
      expect(find.textContaining('14–17'), findsNothing);
      await t.enterText(find.byType(TextField), expire ? '' : '睡眠');
      await t.pump();
      expect(find.textContaining('14–17'), findsNothing);
      expect(
        find.textContaining('12–16'),
        expire ? findsNothing : findsOneWidget,
      );
    });
  }
  testWidgets('撤下及到期同步移除详情、推荐与检索', (t) async {
    final removed = Directory();
    await t.pumpWidget(
      MaterialApp(
        home: Parenting(
          clock: () => DateTime.utc(2027, 1, 30, 23, 59, 58),
          transport: removed,
        ),
      ),
    );
    await t.pump();
    expect(find.textContaining('14–17'), findsOneWidget);
    await t.enterText(find.byType(TextField), '睡眠');
    await t.pump();
    await t.tap(find.text('新生儿'));
    await t.pump();
    expect(find.textContaining('12–16'), findsNothing);
    await t.tap(find.textContaining('14–17'));
    await t.pumpAndSettle();
    expect(find.textContaining('CDC'), findsOneWidget);
    removed.removed = true;
    await t.tap(find.text('刷新公开目录'));
    await t.pump();
    expect(find.textContaining('14–17'), findsNothing);
    await t.enterText(find.byType(TextField), '');
    await t.tap(find.text('全部'));
    await t.pump();
    expect(find.textContaining('14–17'), findsNothing);
    expect(find.textContaining('12–16'), findsOneWidget);
    await t.pump(const Duration(seconds: 3));
    expect(find.textContaining('12–16'), findsNothing);
  });
}

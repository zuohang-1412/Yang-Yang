import 'package:yangyang/features/action_permission.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/action_check.dart';

void scenarios() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));
  testWidgets('排队重新核对、迟到响应、重开和期限隔离', (t) async {
    final late = Completer<String>();
    bool delay = false;
    Future<void> show() async {
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ActionCheck(
                owner: 'Q',
                space: null,
                label: '本人',
                lookup: (_) async => delay ? late.future : '本人',
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      await tap(t, '按操作确认（模拟）');
      await tap(t, '发消息');
      await t.enterText(find.byType(TextField).first, 'YY01');
      await t.enterText(find.byType(TextField).last, '早');
      await t.pumpAndSettle();
    }

    await show();
    await tap(t, '预览本次操作');
    await tap(t, '排队待确认');
    final old = t
        .widget<FilledButton>(find.widgetWithText(FilledButton, '本人确认执行排队消息'))
        .onPressed!;
    delay = true;
    old();
    await t.pump();
    await tap(t, '暂停授权');
    delay = false;
    await tap(t, '重核并重新授权');
    late.complete('本人');
    old();
    await t.pumpAndSettle();
    expect(find.textContaining('已确认一次'), findsNothing);
    await tap(t, '预览本次操作');
    await tap(t, '排队待确认');
    await tap(t, '本人确认执行排队消息');
    expect(find.textContaining('已确认一次'), findsOneWidget);
    await tap(t, '限时一分钟');
    await tap(t, '预览本次操作');
    await tap(t, '排队待确认');
    await t.pump(const Duration(minutes: 2));
    await t.pumpAndSettle();
    expect(find.textContaining('已排队'), findsNothing);
    await t.pumpWidget(const SizedBox());
    ActionPermission.reopen();
    await show();
    expect(find.textContaining('已到期'), findsOneWidget);
    await tap(t, '授权历史');
    expect(find.textContaining('已暂停，'), findsOneWidget);
    for (final scope in [
      ['Q', 'home', 'message', 'YY01'],
      ['B', null, 'message', 'YY01'],
      ['Q', null, 'message', 'YY02'],
    ]) {
      final other = ActionPermission.forGrant(scope);
      await t.pumpAndSettle();
      expect(other.allowed, isTrue);
    }
  });
  testWidgets('对象撤权、越权、重入与同名切换', (t) async {
    final grants = fixtures('A', '1');
    final late = Completer<String>();
    var calls = 0;
    var delay = false;
    Future<void> panel(String owner, String space) async {
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ActionCheck(
                owner: owner,
                space: space,
                label: '家',
                grants: grants,
                lookup: (_) async {
                  calls++;
                  return delay ? late.future : '家';
                },
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      await tap(t, '按操作确认（模拟）');
      await tap(t, '发消息');
      await t.enterText(find.byType(TextField).last, '早');
    }

    Future<void> preview(String id) async {
      await t.enterText(find.byType(TextField).first, id);
      await t.pumpAndSettle();
      await tap(t, '预览本次操作');
    }

    await panel('A', '1');
    await preview('未知');
    expect(find.textContaining('核对失败'), findsOneWidget);
    await preview('YY01');
    await t.enterText(find.byType(TextField).first, 'YY02');
    await t.pumpAndSettle();
    expect(find.text('本人确认发消息'), findsNothing);
    await preview('YY02');
    grants.remove(('A', '1', Operation.message, 'YY02'));
    await tap(t, '本人确认发消息');
    expect(find.textContaining('核对失败'), findsOneWidget);
    await preview('YY01');
    await tap(t, '分享');
    expect(find.text('本人确认分享'), findsNothing);
    await preview('YY02');
    // Changing action clears the body as well.
    await t.enterText(find.byType(TextField).last, '早');
    await preview('YY02');
    expect(find.textContaining('核对失败'), findsOneWidget);
    await preview('YY01');
    final button = t
        .widget<FilledButton>(find.widgetWithText(FilledButton, '本人确认分享'))
        .onPressed!;
    final before = calls;
    delay = true;
    button();
    button();
    expect(calls, before + 1);
    await panel('A', '2');
    delay = false;
    late.complete('家');
    await t.pumpAndSettle();
    expect(find.textContaining('已确认一次'), findsNothing);
    await preview('YY01');
    expect(find.textContaining('核对失败'), findsOneWidget);
    await panel('B', '1');
    await preview('YY01');
    expect(find.textContaining('核对失败'), findsOneWidget);
  });
  testWidgets('逐项预览、改动失效、失权与一次确认', (t) async {
    String proof = 'A';
    Future<void> showPanel(String owner, String? space) async {
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ActionCheck(
                owner: owner,
                space: space,
                label: '同名',
                lookup: (_) async => proof,
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      await tap(t, '按操作确认（模拟）');
    }

    for (final op in Operation.values) {
      await showPanel(op.name, op == Operation.task ? 'home' : null);
      await tap(t, op.title);
      if (op.manual) {
        expect(find.byType(TextField), findsNothing);
        continue;
      }
      final fields = find.byType(TextField);
      await t.enterText(fields.first, switch (op) {
        Operation.message || Operation.share => 'YY01',
        Operation.calendar => 'C01',
        Operation.task => 'T01',
        Operation.remove => 'R01',
        _ => 'O01',
      });
      await t.enterText(fields.last, '明天');
      Future<void> preview() async {
        await tap(t, '预览本次操作');
      }

      final confirm = '本人确认${op.title}';
      await preview();
      await t.enterText(fields.last, '后天');
      await t.pumpAndSettle();
      expect(find.text(confirm), findsNothing);
      await preview();
      await tap(t, confirm);
      if (op == Operation.remove) await tap(t, '再次确认删除');
      expect(find.textContaining('已确认一次'), findsOneWidget);
      expect(find.text(confirm), findsNothing);
    }
    await showPanel('A', null);
    await t.enterText(find.byType(TextField).first, 'C01');
    await t.enterText(find.byType(TextField).last, '2');
    await tap(t, '预览本次操作');
    proof = 'B';
    await tap(t, '本人确认个人日程变更');
    expect(find.textContaining('核对失败'), findsOneWidget);
  });
}

void main() => scenarios();
Future<void> tap(WidgetTester t, String text) async {
  final f = find.text(text);
  await t.ensureVisible(f);
  await t.pumpAndSettle();
  await t.tap(f);
  await t.pumpAndSettle();
}

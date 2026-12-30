import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/food_guidance.dart';

void main() {
  final now = DateTime.utc(2027, 1, 1);
  test('相同食材分阶段按原文匹配', () {
    expect(lookupFood('孕期', '鲨鱼', now), contains('孕妇'));
    expect(lookupFood('宝宝辅食', ' 鲨鱼 ', now), contains('神经系统'));
    expect(lookupFood('宝宝辅食', '蜂蜜', now), contains('肉毒'));
    for (final name in ['蜂蜜', '鱼', '鲨鱼干', '']) {
      expect(lookupFood('孕期', name, now), isNull);
    }
    expect(lookupFood('其他', '鲨鱼', now), isNull);
  });
  test('复核前和到期均停显', () {
    for (final date in [
      DateTime.utc(2026, 12, 30),
      DateTime.utc(2027, 1, 31),
    ]) {
      expect(lookupFood('孕期', '鲨鱼', date), isNull);
    }
  });

  testWidgets('停留到期和后台清理', (t) async {
    var instant = DateTime.utc(2027, 1, 30, 23, 59, 59);
    await t.pumpWidget(MaterialApp(home: FoodGuidance(clock: () => instant)));
    await t.tap(find.text('宝宝辅食'));
    await t.pump();
    await t.enterText(find.byType(TextField), '蜂蜜');
    await t.tap(find.text('查资料'));
    await t.pump();
    expect(find.textContaining('肉毒'), findsOneWidget);
    instant = DateTime.utc(2027, 1, 31);
    await t.pump(const Duration(seconds: 1));
    expect(find.textContaining('暂时没有可核对的资料'), findsOneWidget);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pump();
    expect(find.byType(TextField), findsNothing);
    await t.tap(find.text('孕期'));
    await t.pump();
    expect(
      t.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );
  });

  testWidgets('会话变化撤下查询', (t) async {
    await t.pumpWidget(MaterialApp(home: FoodGuidance(clock: () => now)));
    await t.tap(find.text('孕期'));
    await t.pump();
    await t.enterText(find.byType(TextField), '剑鱼');
    await t.tap(find.text('查资料'));
    await t.pump();
    expect(find.textContaining('孕妇'), findsOneWidget);
    IdentityRepository.sessionRevision.value++;
    await t.pump();
    expect(find.byType(TextField), findsNothing);
    expect(find.textContaining('孕妇'), findsNothing);
    await t.tap(find.text('宝宝辅食'));
    await t.pump();
    expect(
      t.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );
  });
}

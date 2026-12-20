import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/family/presentation/face_card.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

void main() {
  test('仅接受完整的专属链接，不接受查询参数或网页地址', () {
    final code = 'YYP1-${'a' * 43}';
    expect(parseInvite(' $invitePrefix$code '), code);
    for (final raw in [
      code,
      '$invitePrefix$code?x=1',
      'https://invite/$code',
      '$invitePrefix$code/',
      '$invitePrefix$code#x',
      invitePrefix,
    ]) {
      expect(parseInvite(raw), isNull);
    }
  });
  testWidgets('粘贴非法链接不会提交账号', (t) async {
    await t.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(body: FaceCard(refresh: () {})),
        ),
      ),
    );
    await t.tap(find.text('粘贴邀请链接'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'yangyang://invite/bad');
    await t.tap(find.text('提交账号'));
    await t.pumpAndSettle();
    expect(find.text('请粘贴完整的秧秧邀请链接。'), findsOneWidget);
  });
}

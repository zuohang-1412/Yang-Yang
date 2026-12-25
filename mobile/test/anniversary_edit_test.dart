import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/anniversary.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('纪念日详情整页编辑，回填原日期和提醒，放弃不变，保存保留原 ID', (t) async {
    final prefix = 'anniversary.${sha256.convert(utf8.encode("A"))}';
    FlutterSecureStorage.setMockInitialValues({
      '$prefix.相识': '2021-02-03',
      '$prefix.lead.相识': '3',
    });
    await t.pumpWidget(
      MaterialApp(
        home: Anniversaries(
          owner: 'A',
          verify: () async => true,
          detailId: '相识',
        ),
      ),
    );
    await t.pumpAndSettle();
    Future<void> tap(String text) async {
      final f = find.text(text);
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    expect(find.text('纪念日详情'), findsOneWidget);
    await tap('修改记录');
    expect(find.text('编辑记录'), findsOneWidget);
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.text('相识日'), findsOneWidget);
    expect(find.text('2021年2月3日'), findsOneWidget);
    expect(
      t.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '提前 3 天')).selected,
      isTrue,
    );
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('纪念日详情'), findsOneWidget);
    await tap('修改记录');
    await tap('提前 7 天');
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    await tap('放弃修改');
    expect((await specialDays('A')).single.lead, 3);
    await tap('修改记录');
    await t.enterText(find.byType(TextField), '初次见面');
    await tap('提前 1 天');
    await tap('保存修改');
    expect(find.text('纪念日详情'), findsOneWidget);
    expect(find.text('初次见面'), findsOneWidget);
    final saved = (await specialDays('A')).single;
    expect(saved.id, '相识');
    expect(saved.date, '2021-02-03');
    expect(saved.lead, 1);
    await tap('删除记录');
    await tap('取消');
    expect(find.text('初次见面'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });
}

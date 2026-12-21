import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/app/yangyang_app.dart';

void main() {
  testWidgets('未登录试用，退出清空，返回本人登录页', (t) async {
    FlutterSecureStorage.setMockInitialValues({});
    await t.pumpWidget(const ProviderScope(child: YangYangApp()));
    await t.pumpAndSettle();
    Future<void> tap(String label) async {
      if (label == '试用示例家庭') {
        await t.tap(find.byTooltip('更多'));
        await t.pumpAndSettle();
      }
      await t.ensureVisible(find.text(label));
      await t.pumpAndSettle();
      await t.tap(find.text(label));
      await t.pumpAndSettle();
    }

    await tap('试用示例家庭');
    for (final label in ['档案', '相册', '账本']) {
      if (label != '档案') await tap(label);
      await tap('试着添加一条');
      expect(find.textContaining('刚刚'), findsOneWidget);
    }
    await tap('退出试用');
    await tap('试用示例家庭');
    for (final label in ['档案', '相册', '账本']) {
      if (label != '档案') await tap(label);
      expect(find.textContaining('刚刚'), findsNothing);
    }
    await tap('试着添加一条');
    await tap('撤销添加');
    expect(find.textContaining('刚刚'), findsNothing);
    await tap('试着添加一条');
    await tap('回到本人空间');
    expect(find.textContaining('刚刚'), findsNothing);
    expect(find.text('手机号登录或注册'), findsOneWidget);
    expect(find.textContaining('小芽'), findsNothing);
    expect(await const FlutterSecureStorage().readAll(), isEmpty);
  });
}

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/app/yangyang_app.dart';

void main() {
  testWidgets('退出试用和回到本人空间都保留已有的虚构存储项', (t) async {
    const original = {
      'fixture.profile': '虚构家庭甲',
      'fixture.album': '虚构相册乙',
      'fixture.ledger': '12',
    };
    FlutterSecureStorage.setMockInitialValues({...original});
    await t.pumpWidget(const ProviderScope(child: YangYangApp()));
    await t.pumpAndSettle();
    for (final exit in ['退出试用', '回到本人空间']) {
      for (final action in ['试用示例家庭', '试着添加一条', exit]) {
        if (action == '试用示例家庭') {
          await t.tap(find.byTooltip('更多'));
          await t.pumpAndSettle();
        }
        await t.ensureVisible(find.text(action));
        await t.pumpAndSettle();
        await t.tap(find.text(action));
        await t.pumpAndSettle();
      }
      expect(await const FlutterSecureStorage().readAll(), original);
    }
  });
}

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/app/yangyang_app.dart';

void main() {
  testWidgets('登录页不提供示例家庭、模拟短信或复核登录', (t) async {
    const original = {'fixture.profile': '虚构家庭甲'};
    FlutterSecureStorage.setMockInitialValues({...original});
    await t.pumpWidget(const ProviderScope(child: YangYangApp()));
    await t.pumpAndSettle();
    expect(find.text('手机号登录'), findsOneWidget);
    expect(find.byTooltip('更多'), findsNothing);
    for (final label in ['试用示例家庭', '找回本人账号', '模拟', '验证码']) {
      expect(find.textContaining(label), findsNothing);
    }
    expect(await const FlutterSecureStorage().readAll(), original);
  });
}

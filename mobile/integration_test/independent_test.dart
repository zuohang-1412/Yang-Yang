import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/identity/presentation/independent_screen.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('本人另行申请，监护人确认后本人核对结果', (t) async {
    Future<void> open(String token) async {
      await t.pumpWidget(const SizedBox.shrink());
      FlutterSecureStorage.setMockInitialValues({
        IdentityRepository.sessionKey: token,
      });
      await t.pumpWidget(
        const ProviderScope(child: MaterialApp(home: IndependentScreen())),
      );
      await t.pumpAndSettle();
    }

    Future<void> wait(String label) async {
      for (
        var i = 0;
        i < 60 && find.textContaining(label).evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 200));
      }
      expect(find.textContaining(label), findsWidgets);
    }

    Future<void> tap(String label) async {
      await wait(label);
      await t.ensureVisible(find.text(label));
      await t.tap(find.text(label));
      await t.pumpAndSettle();
    }

    const n = int.fromEnvironment('YY_FIXTURE');
    expect(n, inInclusiveRange(1000, 9995));
    expect(Uri.parse(Transport.origin).host, '127.0.0.1');
    final transport = Transport();
    addTearDown(transport.close);
    final data = await transport.send('POST', '/fixture/$n/seed');
    const preview = '预览结束代管的影响';
    await open(data['kid']);
    await tap(preview);
    await wait('依赖代管资格的分享');
    await wait('主要代管');
    await wait('绑定后已失效');
    await tap('暂缓');
    await wait('未提交');
    await tap(preview);
    await tap('申请独立管理');
    await wait('等待全部');
    await open(data['a']);
    await tap(preview);
    await tap('同意交接');
    await wait('已提交');
    await open(data['kid']);
    await wait('等待全部');
    await open(data['b']);
    await tap(preview);
    await tap('同意交接');
    await wait('交接完成');
    await open(data['kid']);
    await wait('已由本人独立管理');
    expect(find.text(preview), findsNothing);
    await open(data['adult']);
    await tap(preview);
    await wait('没有待复核');
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    await t.enterText(find.byType(TextField), data['proof']);
    FocusManager.instance.primaryFocus?.unfocus();
    await t.pumpAndSettle();
    await tap('核验并结束代管');
    await wait('已由本人独立管理');
    expect(find.text(preview), findsNothing);
  });
}

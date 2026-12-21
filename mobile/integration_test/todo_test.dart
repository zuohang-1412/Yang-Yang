import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // Let iOS finish publishing its initial accessibility state before the test.
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('待办与换号', (t) async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    c.listen(identityProvider, (_, _) {});
    final repo = c.read(identityProvider);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    const marker = 'test.707b';
    final previous = await vault.read(key: marker);
    final cold = previous != null;
    late final Future<void> resendReady;
    if (!cold) {
      final sms = await repo.sendCode(
        Platform.isIOS ? '10000009353' : '10000009354',
      );
      resendReady = Future<void>.delayed(Duration(seconds: sms.retryAfter + 3));
      await repo.verify(sms, sms.developmentCode, '禾');
    }
    final owner = (await repo.diaryOwner())!;
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await t.pumpAndSettle();
    Future<void> tap(String s) async {
      final f = find.text(s);
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await tap('私人日记');
    for (int i = 0; i < 60 && find.byType(TextField).evaluate().isEmpty; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }

    final list = t.widget<ListView>(find.byType(ListView).last).controller!;
    list.jumpTo(list.position.maxScrollExtent);
    await t.pumpAndSettle();
    await tap('待办');
    expect(list.offset, 0);
    Future<void> waitFor(bool Function() ready) async {
      for (int i = 0; i < 100 && !ready(); i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(ready(), isTrue);
    }

    await waitFor(
      () => t.widget<TextField>(find.byType(TextField).first).enabled == true,
    );

    Future<void> create(String title) async {
      await t.enterText(find.byType(TextField).first, title);
      final save = find.widgetWithText(FilledButton, '保存待办');
      if (cold) {
        await t.ensureVisible(save);
        await t.pumpAndSettle();
        await t.tap(save.hitTestable());
      } else {
        final button = t.widget<FilledButton>(save);
        button.onPressed!();
        button.onPressed!();
      }
      await t.pumpAndSettle();
      await waitFor(() => find.text('$title · 未指派').evaluate().isNotEmpty);
      expect(find.text('$title · 未指派'), findsOneWidget);
    }

    if (!cold) {
      await create('周末去看海');
      await repo.signOut();
      await t.pumpAndSettle();

      expect(find.text('保存待办'), findsNothing);
      final other = await repo.sendCode(
        Platform.isIOS ? '10000009363' : '10000009364',
      );
      await repo.verify(other, other.developmentCode, '阿远');

      expect(await todoRows((await repo.diaryOwner())!), isEmpty);
      await repo.signOut();
      // 本地模拟短信同号重发间隔为一分钟。
      await resendReady;
      final again = await repo.sendCode(
        Platform.isIOS ? '10000009353' : '10000009354',
      );
      await repo.verify(again, again.developmentCode, '禾');

      expect((await todoRows(owner)).map((e) => e.title), ['周末去看海']);
      await vault.write(key: marker, value: owner);
    } else {
      expect(find.text('周末去看海 · 未指派'), findsOneWidget);
      if (previous == owner) {
        await create('离线买水');
        await vault.write(key: marker, value: 'done.$owner');
      } else {
        expect(previous, 'done.$owner');
        expect(find.text('离线买水 · 未指派'), findsOneWidget);
        await vault.delete(key: marker);
      }
    }
    debugPrint('TODO_OK cold=$cold');
  });
}

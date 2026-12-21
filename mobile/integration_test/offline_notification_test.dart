import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/features/reminders.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // Only after manual_text_test on an isolated AVD, with the local API stopped.
  testWidgets(
    'Android 断网前台提醒与恢复',
    (t) async {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      c.listen(identityProvider, (_, _) {});
      final owner = (await c.read(identityProvider).diaryOwner())!;
      final todo = (await todoRows(owner)).single;
      expect(todo.title, '虚构待办');
      expect(todo.due, lessThan(DateTime.now().millisecondsSinceEpoch));
      final key = 'reminders.v1.$owner';
      final old = (await vault.read(key: key))!;
      final data = jsonDecode(old);
      expect(data['seen'], isNotEmpty);
      expect(await alerts.invokeMethod<bool>('authorized'), true);
      try {
        data['seen'] = [];
        await vault.write(key: key, value: jsonEncode(data));
        await t.pumpWidget(
          UncontrolledProviderScope(container: c, child: const YangYangApp()),
        );
        for (var i = 0; i < 100 && find.text('重新连接').evaluate().isEmpty; i++) {
          await t.pump(const Duration(milliseconds: 100));
        }
        expect(find.text('重新连接'), findsOneWidget);
        await t.pump(const Duration(seconds: 2));
        expect(jsonDecode((await vault.read(key: key))!)['seen'], hasLength(1));
        debugPrint('inspect notification 715');
        await t.pump(const Duration(seconds: 15));
      } finally {
        await t.pumpWidget(const SizedBox.shrink());
        await alerts.invokeMethod<void>('clear');
        await vault.write(key: key, value: old);
        expect(await vault.read(key: key), old);
      }
    },
    skip:
        !Platform.isAndroid ||
        !const bool.fromEnvironment('TEST_SYSTEM_NOTIFICATION'),
  );
}

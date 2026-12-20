import 'dart:io';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:yangyang/features/diary_store.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // Let iOS finish publishing its initial accessibility state before the test.
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('日记两次启动', (t) async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    c.listen(identityProvider, (_, _) {});
    final repo = c.read(identityProvider);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    const marker = 'test.diary.611';
    final previous = await vault.read(key: marker);
    final cold = previous != null;
    if (!cold) {
      final sms = await repo.sendCode(
        Platform.isIOS ? '10000006113' : '10000006114',
      );
      await repo.verify(sms, sms.developmentCode, '禾');
    }
    final owner = (await repo.diaryOwner())!;
    final pref = 'yangyang.development.preference.$owner.personal';
    final before = await vault.read(key: pref);
    final prior = await diaryRows(owner);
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
    if (!cold) {
      await tap('约会');
      await t.enterText(find.byType(TextField).first, '小雨');
      await t.enterText(find.byType(TextField).last, '虚构湖畔初见');
      FocusManager.instance.primaryFocus?.unfocus();
      await tap('保存到本机');
      for (
        int i = 0;
        i < 100 && find.text('已加密保存在本机').evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('已加密保存在本机'), findsOneWidget);
    }
    for (int i = 0; i < 60 && find.text('虚构湖畔初见').evaluate().isEmpty; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('虚构湖畔初见'), findsWidgets);
    expect(find.textContaining('约会 · 小雨'), findsWidgets);
    final rows = await diaryRows(owner);
    expect(rows.length, prior.length + (cold ? 0 : 1));
    final row = rows.first;
    expect(row['author'], owner);
    expect(row['body'], '虚构湖畔初见');
    expect(row['backup'], false);
    expect(await vault.read(key: pref), before);
    final fingerprint = sha256
        .convert(utf8.encode("$owner/${row['id']}"))
        .toString();
    if (cold) {
      expect(fingerprint, previous);
      await vault.delete(key: marker);
    } else {
      await vault.write(key: marker, value: fingerprint);
    }
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpAndSettle();
    debugPrint('DIARY_MATCH $fingerprint');
    debugPrint(cold ? 'DIARY_COLD_OK' : 'DIARY_SAVE_OK');
  });
}

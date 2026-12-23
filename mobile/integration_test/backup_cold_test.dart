import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/backup_copy.dart';
import 'package:yangyang/features/reminders.dart' show vault;

import 'accounts.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('保留安装，断网强停重开与恢复联网', (t) async {
    await Future<void>.delayed(const Duration(seconds: 1));
    const run = String.fromEnvironment('BACKUP_COLD_RUN');
    expect(run, isNotEmpty);
    final marker = 'backup-cold-$run';
    final stage = await vault.read(key: marker);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    container.listen(identityProvider, (_, _) {});
    final repo = container.read(identityProvider);
    Future<void> append(String owner, String body) async {
      await diaryRows(
        owner,
        appendActive: () => true,
        append: {
          'kind': '日记',
          'author': owner,
          'body': body,
          'time': DateTime.now().toIso8601String(),
          'backup': true,
        },
      );
    }

    if (stage == null) {
      final owner = (await testAccount(
        repo,
        '139${DateTime.now().microsecondsSinceEpoch.toString().substring(8)}',
        '虚构冷启动',
      )).profile.yangyangId;
      await append(owner, '虚构旧日记');
      final rows = await diaryRows(owner);
      await createArchive(
        owner,
        '个人',
        recoveryCode(),
        utf8.encode(jsonEncode({'owner': owner, 'scope': '个人', 'items': rows})),
        (r) => repo.authenticated((a, t) => a.backupBlock(r, t)),
        () async => await repo.diaryOwner() == owner,
      );
      final receipt = (await repo.authenticated((a, t) => a.backupIndex(t)))
          .entries
          .single;
      await vault.write(key: marker, value: 'offline.${receipt.archive}');
      debugPrint('BACKUP_COLD_ONLINE_OK');
      return;
    }
    final owner = (await repo.diaryOwner())!;
    final rows = await diaryRows(owner);
    expect(rows.any((r) => r['body'] == '虚构旧日记'), isTrue);
    if (stage.startsWith('offline.')) {
      await expectLater(
        repo.authenticated((a, t) => a.backupIndex(t)),
        throwsA(isA<ApiFailure>()),
      );
      await append(owner, '虚构断网新增');
      expect((await diaryRows(owner)).length, 2);
      await vault.write(key: marker, value: 'again.${stage.split(".").last}');
      debugPrint('BACKUP_COLD_OFFLINE_OK');
      return;
    }
    expect(rows.any((r) => r['body'] == '虚构断网新增'), isTrue);
    if (stage.startsWith('again.')) {
      await expectLater(
        repo.authenticated((a, t) => a.backupIndex(t)),
        throwsA(isA<ApiFailure>()),
      );
      await vault.write(
        key: marker,
        value: 'reconnect.${stage.split(".").last}',
      );
      debugPrint('BACKUP_COLD_SECOND_OK');
      return;
    }
    final info = (await repo.authenticated((a, t) => a.backupIndex(t)))
        .entries
        .single;
    expect(info.archive, stage.split('.').last);
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const YangYangApp(),
      ),
    );
    for (final f in [
      find.byTooltip('提醒与免打扰'),
      find.byTooltip('免费额度'),
      find.text('核对同步和备份内容'),
    ]) {
      for (int i = 0; i < 80 && !t.any(f); i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      await Scrollable.ensureVisible(t.element(f), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }
    for (int i = 0; i < 80 && !t.any(find.textContaining('端到端加密')); i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.textContaining('端到端加密'), findsOneWidget);
    await vault.delete(key: marker);
    debugPrint('BACKUP_COLD_RECONNECTED_OK');
  });
}

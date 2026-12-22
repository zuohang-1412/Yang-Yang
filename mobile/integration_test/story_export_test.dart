import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Local extends IdentityRepository {
  _Local() : super(ApiClient(Transport()), const FlutterSecureStorage());
  @override
  Future<Profile?> restore() async =>
      Profile(yangyangId: owner, nickname: '虚构禾禾');
  final owner = 'fixture-${DateTime.now().microsecondsSinceEpoch}';
  @override
  Future<String?> diaryOwner() async => owner;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('从首页进入时光并预览所选故事', (t) async {
    final repo = _Local();
    final c = ProviderContainer(
      overrides: [identityProvider.overrideWithValue(repo)],
    );
    addTearDown(c.dispose);
    const png =
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';
    debugPrint('PNG ${sha256.convert(base64Decode(png))}');
    await diaryRows(
      repo.owner,
      appendActive: () => true,
      append: {
        'author': repo.owner,
        'kind': '时光日记',
        'subject': '自己',
        'body': '虚构故事115',
        'time': DateTime.now().toIso8601String(),
        'photo': png,
      },
    );
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await t.pumpAndSettle();
    Future<void> hit(String label) async {
      final f = find.text(label);
      for (var i = 0; i < 60 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(f, findsWidgets, reason: label);
      await Scrollable.ensureVisible(t.element(f.last), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(f.last);
      await t.pumpAndSettle();
    }

    await hit('私人日记');
    await hit('时光');
    await hit('只看时光日记');
    await hit('选入导出');
    await hit('预览导出（1）');
    await hit('取消导出');
    await hit('选入导出');
    await hit('预览导出（1）');
    if (const bool.fromEnvironment('LOCAL_SAVE')) {
      await hit('确认导出');
      for (
        int i = 0;
        i < 1200 && find.textContaining('已导出到').evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 150));
      }
      expect(find.textContaining('已导出到'), findsOneWidget);
    }
  });
}

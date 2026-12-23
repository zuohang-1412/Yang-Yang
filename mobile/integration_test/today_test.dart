import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'accounts.dart';

import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/archive_marks.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class _Disconnect extends Transport {
  bool offline = false;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline && path.endsWith('/personal-archive')) {
      throw const ApiFailure('network');
    }
    return super.send(method, path, body: body, token: token);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // Let iOS finish publishing its initial accessibility state before the test.
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('首页只汇总本人今天的记录和私人待办，退出清空', (t) async {
    final link = _Disconnect();
    addTearDown(link.close);
    final c = ProviderContainer(
      overrides: [
        identityProvider.overrideWithValue(
          IdentityRepository(
            ApiClient(link),
            const FlutterSecureStorage(
              iOptions: IOSOptions(
                accessibility: KeychainAccessibility.unlocked_this_device,
              ),
            ),
          ),
        ),
      ],
    );
    addTearDown(c.dispose);
    c.listen(identityProvider, (_, _) {});
    final repo = c.read(identityProvider);

    final suffix = DateTime.now().microsecondsSinceEpoch.toString();
    final phone = '139${suffix.substring(suffix.length - 8)}';
    await testAccount(repo, phone, '禾');
    final owner = (await repo.diaryOwner())!;
    Future<bool> verify() async => await repo.diaryOwner() == owner;
    final now = DateTime.now();
    await diaryRows(
      owner,
      append: {
        'author': owner,
        'subject': '自己',
        'date': false,
        'time': now.toIso8601String(),
        'text': '虚构正文',
      },
    );
    for (final title in ['虚构缓存', '虚构散步']) {
      final rows = await todoRows(owner, append: title, verify: verify);
      await todoDue(owner, rows.first.id, now.millisecondsSinceEpoch, verify);
      if (title == '虚构缓存') {
        await todoState(owner, rows.first.id, 'sent', verify);
      }
    }
    expect((await homeSummary(owner, now)).todayTodos, 1);
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await t.pumpAndSettle();

    final counts = find.text('今天记录 1 条 · 待办 1 项');
    for (int i = 0; i < 100 && !t.any(counts); i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(counts, findsOneWidget);
    expect(find.text('虚构散步'), findsOneWidget);
    expect(find.text('虚构缓存'), findsNothing);
    expect(find.text('虚构正文'), findsNothing);
    expect(find.text('记事 · 自己'), findsOneWidget);
    final api = ApiClient(link);
    final other = await testSession(api, phone, '禾');
    await repo.authenticated((a, t) async {
      final code = (await a.deviceBoard(t)).pending.single.code;
      await a.approveDevice(
        DeviceApproval(password: testPassword, recover: false, code: code),
        t,
      );
    });
    final key = archiveKey(owner, (await diaryRows(owner)).single['id']);
    await api.markPersonal(
      ArchiveChange(owner: owner, story: key, version: 0, archived: true),
      other.token,
    );
    Future<void> until(String label) async {
      for (int i = 0; i < 150 && !t.any(find.text(label)); i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.text(label), findsOneWidget);
      expect(find.text('记事 · 自己'), findsNothing);
      expect(find.text('虚构散步'), findsOneWidget);
    }

    await until('今天记录 0 条 · 待办 1 项');
    link.offline = true;
    await until('记录待核对 · 待办 1 项');
    link.offline = false;
    await until('今天记录 0 条 · 待办 1 项');
    await t.ensureVisible(find.text('虚构散步'));
    await t.tap(find.text('虚构散步'));
    await t.pumpAndSettle();
    expect(counts, findsNothing);
    await repo.signOut();
    await t.pumpAndSettle();
    expect(find.text('虚构散步'), findsNothing);
  });
}

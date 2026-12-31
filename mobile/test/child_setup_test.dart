import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/child_mode.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/features/playlist.dart';

class _Parent extends Fake implements IdentityRepository {
  bool offline = false, revoked = false;
  @override
  Future<List<LetterChild>> letterChildren(String owner, int revision) async {
    if (offline) throw StateError('offline');
    return [
      if (!revoked)
        (
          storyRef: 'story',
          target: 'home/kid/grant',
          label: '测试档案',
          version: 1,
        ),
    ];
  }
}

void main() {
  testWidgets('无效、未来及未结束的登记不入账，编辑须重新核对，失权收起记录', (t) async {
    FlutterSecureStorage.setMockInitialValues({});
    final repo = _Parent();
    await t.pumpWidget(
      MaterialApp(home: ChildSetup(repo, 'fiction', const [])),
    );
    await t.pumpAndSettle();
    Future<void> click(String label) async {
      final f = find.text(label);
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await click('测试档案');
    final fields = find.byType(TextField);
    await t.enterText(fields.first, '平板');
    await t.enterText(fields.last, '10');
    for (final stamp in [
      '0000-01-01 00:00',
      '2025-02-29 09:00',
      '9999-01-01 12:00',
      DateTime.now().toString().substring(0, 16),
    ]) {
      await t.enterText(fields.at(1), stamp);
      await click('登记时长');
      expect(find.textContaining('合计'), findsNothing);
    }
    await t.enterText(fields.at(1), '2024-01-01 09:00');
    await click('登记时长');
    await t.enterText(fields.first, '手机');
    await click('登记时长');
    const merge = '已核对，合并重叠时间';
    expect(find.text(merge), findsOneWidget);
    await t.enterText(fields.last, '15');
    await t.pump();
    expect(find.text(merge), findsNothing);
    await click('登记时长');
    expect(find.text(merge), findsOneWidget);
    repo.revoked = true;
    await click(merge);
    expect(find.textContaining('合计'), findsNothing);
  });
  testWidgets('断网冷启不展示内容，恢复后只取授权版本，名单撤权后停止展示', (t) async {
    final repo = _Parent()..offline = true;
    final story = Track('故事', '甲', 0, null, audio: 'AA==')..note = '不可见';
    FlutterSecureStorage.setMockInitialValues({
      'yangyang.device.child.v1': jsonEncode([
        'fiction',
        'story/grant',
        3,
        [childTrackId(story)],
        DateTime.now().add(const Duration(minutes: 5)).millisecondsSinceEpoch,
      ]),
      '${IdentityRepository.sessionKey}.playlist.fiction': jsonEncode([
        story.json(),
      ]),
    });
    await t.pumpWidget(
      ProviderScope(
        overrides: [identityProvider.overrideWithValue(repo)],
        child: const ChildGate(child: Text('成人')),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('成人', skipOffstage: false), findsNothing);
    expect(find.text('故事'), findsNothing);
    repo.offline = false;
    await t.tap(find.text('重新核对'));
    await t.pumpAndSettle();
    expect(find.text('故事'), findsOneWidget);
    expect(find.text('不可见'), findsNothing);
    repo.revoked = true;
    await t.pump(const Duration(seconds: 16));
    await t.pumpAndSettle();
    expect(find.text('故事'), findsNothing);
    expect(find.text('成人', skipOffstage: false), findsNothing);
    await t.pumpWidget(const SizedBox());
  });
}

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/media_redaction.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/sharing.dart';

class _Delayed extends Fake implements IdentityRepository {
  final reply = Completer<MaskResult>();
  int version = 1;
  @override
  Future<T> authenticatedOwner<T>(
    String owner,
    Future<T> Function(ApiClient, String) operation,
  ) async {
    if (T == PhotoPermissions) {
      return const PhotoPermissions(revision: 'ok', subjects: []) as T;
    }
    if (T == RecordUpdate) {
      return RecordUpdate(
        kind: 'diary',
        record: 'r',
        version: version,
        payload: '{"photo":"YQ=="}',
      ) as T;
    }
    return await reply.future as T;
  }
}

void main() {
  Future<void> open(WidgetTester t, _Delayed repo) async {
    await t.pumpWidget(
      MaterialApp(
        home: MediaRedaction(
          owner: 'o',
          home: const LocalFamily(
            familyId: 'h',
            member: 'm',
            name: '家',
            names: '',
          ),
          repo: repo,
          rows: const [
            {'author': 'o', 'id': 'r', 'photo': 'YQ=='},
          ],
          sharingNote: '杯盖好洗',
          sourceVersion: 1,
        ),
      ),
    );
  }

  testWidgets('确认后更改范围须再确认，单独的源版本变化清除画面和范围', (t) async {
    final repo = _Delayed();
    const png =
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';
    repo.reply.complete(
      const MaskResult(
        frames: [MaskFrame(image: png)],
        width: 1,
        height: 1,
        data: png,
        extension: 'png',
      ),
    );
    await open(t, repo);
    Future<void> press(String label) async {
      final target = find.textContaining(label);
      await Scrollable.ensureVisible(t.element(target), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(target);
      await t.pumpAndSettle();
    }

    await press('核对转交权限');
    await press('查看原片');
    final image = t.widget<Image>(find.byType(Image));
    await t.runAsync(
      () => precacheImage(image.image, t.element(find.byType(Image))),
    );
    await t.pumpAndSettle();
    expect(
      t.widget<CheckboxListTile>(find.byType(CheckboxListTile)).onChanged,
      isNotNull,
    );
    await press('已核对权利');
    await press('社区成员');
    await press('禁止转载');
    await press('本人确认范围');
    expect(find.textContaining('已确认 ·'), findsOneWidget);
    await press('仅站内转载');
    expect(find.textContaining('已确认 ·'), findsNothing);
    await press('本人确认范围');
    expect(find.textContaining('已确认 ·'), findsOneWidget);
    repo.version++;
    await t.pump(const Duration(seconds: 4));
    await t.pumpAndSettle();
    expect(find.textContaining('已确认 ·'), findsNothing);
    expect(find.text('社区成员'), findsNothing);
    expect(find.textContaining('Share.'), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('取消后迟到成品不能复活，版本变化拒绝重新核对', (t) async {
    final repo = _Delayed();
    await open(t, repo);
    await t.tap(find.text('核对转交权限'));
    await t.pumpAndSettle();
    await t.tap(find.text('查看原片'));
    await t.pump();
    await t.tap(find.text('取消处理'));
    await t.pump();
    repo.reply.complete(
      const MaskResult(
        frames: [],
        width: 1,
        height: 1,
        data: 'late',
        extension: 'png',
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('已取消处理'), findsOneWidget);
    expect(find.textContaining('Share.'), findsNothing);
    repo.version++;
    await t.tap(find.text('核对转交权限'));
    await t.pumpAndSettle();
    expect(find.textContaining('未完成'), findsOneWidget);
    expect(find.text('查看原片'), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  test('独立文字稿只接受正文，不接收路径、身份线索、附件或空稿', () {
    for (final text in ['木勺太短', '杯盖好洗']) {
      expect(validNote(text), isTrue);
    }
    for (final text in [
      '',
      '儿童姓名小禾',
      '快递单',
      '学校',
      'private://a',
      '13800000000',
      '/Users/home',
      '照片.jpg',
      '身份证',
    ]) {
      expect(validNote(text), isFalse);
    }
  });
  test('多人、儿童、附件、撤回或版本不符都不能作为来源', () {
    final row = <String, dynamic>{'photo': 'a'};
    expect(shareable(row, 1, 1), isTrue);
    expect(shareable(row, 2, 1), isFalse);
    for (final key in [
      'journalPeople',
      'memberKey',
      'attachments',
      'revoked',
      'permissions',
      'childId',
      'address',
      'trashedAt',
    ]) {
      expect(shareable({...row, key: 'private'}, 1, 1), isFalse);
    }
  });
}

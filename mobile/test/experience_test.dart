import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/features/identity/presentation/experience.dart';

class _Reader extends Fake implements IdentityRepository {
  final queue = <Future<ExperienceView>>[];
  @override
  Future<T> authenticatedOwner<T>(
    String owner,
    Future<T> Function(ApiClient, String) operation,
  ) async => (await queue.removeAt(0)) as T;
}

void main() {
  const sample = ExperienceView(
    version: 1,
    posts: [
      PostSummary(
        key: 'a',
        topic: '示例',
        source: '旧来源',
        kind: '设计',
        content: '旧正文',
      ),
    ],
  );
  for (final reason in ['撤回', '下架', '保护停显', '封禁', '注销', '屏蔽', '换号']) {
    testWidgets('$reason 后旧响应不回填', (t) async {
      final late = Completer<ExperienceView>();
      final repo = _Reader()
        ..queue.addAll([
          late.future,
          Future.value(const ExperienceView(posts: [], version: 2)),
        ]);
      await t.pumpWidget(MaterialApp(home: ExperiencePage('本人', repo)));
      if (reason == '换号') IdentityRepository.sessionRevision.value++;
      late.complete(sample);
      await t.pumpAndSettle();
      expect(find.textContaining('旧来源'), findsNothing);
      expect(find.textContaining('旧正文'), findsNothing);
    });
  }
  testWidgets('断网后可重试', (t) async {
    final pending = Completer<ExperienceView>();
    final repo = _Reader()
      ..queue.addAll([
        pending.future,
        Future.value(sample),
        Future.value(sample),
      ]);
    await t.pumpWidget(MaterialApp(home: ExperiencePage('本人', repo)));
    pending.completeError(StateError('断网'));
    await t.pumpAndSettle();
    await t.tap(find.text('重试'));
    await t.pumpAndSettle();
    expect(find.textContaining('旧正文'), findsOneWidget);
  });

  for (final author in [true, false]) {
    testWidgets(author ? '同文双问独立回复，取消仅清所选回复' : '追评私稿不能经提问发送', (t) async {
      final detail = ExperienceView(
        posts: sample.posts,
        version: 1,
        author: author,
        threads: const [
          Exchange(key: 'one', question: '甲问', answer: ''),
          Exchange(key: 'two', question: '乙问', answer: ''),
        ],
      );
      final repo = _Reader()
        ..queue.addAll([
          for (final value in [sample, sample, detail, detail])
            Future.value(value),
        ]);
      await t.pumpWidget(MaterialApp(home: ExperiencePage('本人', repo)));
      await t.pumpAndSettle();
      await t.tap(find.text('旧正文'));
      await t.pumpAndSettle();
      Future<void> click(Finder f) async {
        await t.ensureVisible(f);
        await t.pumpAndSettle();
        await t.tap(f);
        await t.pumpAndSettle();
      }

      await t.enterText(find.byKey(const ValueKey('practice')), '私稿');
      if (author) {
        final first = find.byKey(const ValueKey('one'));
        final second = find.byKey(const ValueKey('two'));
        await t.enterText(first, '给甲');
        await click(find.text('回复此问').last);
        expect(t.widget<TextField>(second).controller!.text, isEmpty);
        await t.enterText(second, '给乙');
        await click(find.text('取消回复').first);
        expect(t.widget<TextField>(first).controller!.text, isEmpty);
        expect(t.widget<TextField>(second).controller!.text, '给乙');
      } else {
        await click(find.text('私密提问'));
      }
      expect(
        t
            .widget<TextField>(find.byKey(const ValueKey('practice')))
            .controller!
            .text,
        '私稿',
      );
      expect(find.text('旧正文'), findsOneWidget);
    });
  }
}

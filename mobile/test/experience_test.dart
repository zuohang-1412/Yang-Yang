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
  testWidgets('推荐响应到达前治理版本变化，旧列表不得显示', (t) async {
    const removed = ExperienceView(version: 2, posts: []);
    final pending = Completer<ExperienceView>();
    final repo = _Reader()
      ..queue.addAll([
        Future.value(sample),
        pending.future,
        Future.value(removed),
      ]);
    await t.pumpWidget(
      MaterialApp(home: ExperiencePage('本人', repo, feed: true)),
    );
    await t.pump();
    pending.complete(sample);
    await t.pumpAndSettle();
    expect(find.text('旧正文'), findsNothing);
    expect(find.text('重试'), findsOneWidget);
  });

  testWidgets('同龄家庭食谱取消、失败重试、清除后迟到结果丢弃', (t) async {
    final pending = Completer<ExperienceView>(),
        failure = Completer<ExperienceView>();
    const cleared = ExperienceView(version: 1, generation: 1, posts: []);
    final repo = _Reader()
      ..queue.addAll([
        Future.value(sample),
        Future.value(sample),
        failure.future,
        Future.value(sample),
        Future.value(sample),
        pending.future,
        Future.value(cleared),
        Future.value(cleared),
      ]);
    await t.pumpWidget(MaterialApp(home: ExperiencePage('本人', repo)));
    await t.pumpAndSettle();
    final input = find.byType(TextField).first;
    await t.enterText(input, '同龄家庭食谱');
    await t.tap(find.byTooltip('取消搜索'));
    await t.pumpAndSettle();
    expect(find.text('同龄家庭食谱'), findsNothing);
    await t.enterText(input, '同龄家庭食谱');
    await t.tap(find.text('检索'));
    failure.completeError(StateError('断网'));
    await t.pumpAndSettle();
    await t.tap(find.text('重试'));
    await t.pumpAndSettle();
    expect(find.text('旧正文'), findsOneWidget);
    await t.tap(find.text('检索'));
    await t.pump();
    await t.tap(find.text('清除记录'));
    await t.pumpAndSettle();
    pending.complete(sample);
    await t.pumpAndSettle();
    expect(find.text('旧正文'), findsNothing);
    expect(find.text('同龄家庭食谱'), findsNothing);
    expect(repo.queue, isEmpty);
  });
  testWidgets('首次核对前禁止清除，过期清除展示新记录并提示复核', (t) async {
    final first = Completer<ExperienceView>();
    const newer = ExperienceView(
      version: 1,
      generation: 1,
      posts: [],
      history: [SearchTerm(term: '新词')],
    );
    final repo = _Reader()
      ..queue.addAll([
        first.future,
        Future.value(sample),
        Future.value(newer),
        Future.value(newer),
      ]);
    await t.pumpWidget(MaterialApp(home: ExperiencePage('本人', repo)));
    final clear = find.widgetWithText(OutlinedButton, '清除记录');
    expect(t.widget<OutlinedButton>(clear).onPressed, isNull);
    first.complete(sample);
    await t.pumpAndSettle();
    await t.tap(clear);
    await t.pumpAndSettle();
    expect(find.text('新词'), findsOneWidget);
    expect(find.textContaining('记录已变化'), findsOneWidget);
  });
  testWidgets('异端清除仅清搜索词，治理变化才撤下详情及私稿', (t) async {
    const cleared = ExperienceView(version: 1, generation: 1, posts: []);
    final repo = _Reader()
      ..queue.addAll([
        for (final value in [
          sample,
          sample,
          sample,
          sample,
          cleared,
          cleared,
          const ExperienceView(version: 2, generation: 1, posts: []),
        ])
          Future.value(value),
      ]);
    await t.pumpWidget(MaterialApp(home: ExperiencePage('本人', repo)));
    await t.pumpAndSettle();
    final query = find.byType(TextField).first;
    await t.enterText(query, '旧搜索');
    await t.tap(find.text('旧正文'));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const ValueKey('question')), '私问草稿');
    await t.enterText(find.byKey(const ValueKey('practice')), '实践草稿');
    for (var i = 0; i < 2; i++) {
      await t.pump(const Duration(seconds: 4));
      await t.pump();
      expect(find.text('旧搜索'), findsNothing);
      expect(find.text('私问草稿'), findsOneWidget);
      expect(find.text('实践草稿'), findsOneWidget);
    }
    await t.pump(const Duration(seconds: 4));
    await t.pump();
    expect(find.text('旧正文'), findsNothing);
    expect(find.text('实践草稿'), findsNothing);
  });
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

      expect(find.text('清除记录'), findsNothing);
      expect(find.byTooltip('取消搜索'), findsNothing);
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

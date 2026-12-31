import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart' show CourseEntry;
import 'package:yangyang/features/bookshelf.dart' show shelfPosition;
import 'package:yangyang/features/child_mode.dart';
import 'package:yangyang/features/food_batch.dart';
import 'package:yangyang/features/food_guidance.dart';
import 'package:yangyang/features/food_trial.dart';
import 'package:yangyang/features/formula_label.dart';
import 'package:yangyang/features/object_book.dart';
import 'package:yangyang/features/parenting.dart';
import 'package:yangyang/features/play_book.dart';
import 'package:yangyang/features/playlist.dart';
import 'package:yangyang/features/scene_store.dart';
import 'package:yangyang/features/soothing.dart' show whiteNoise;
import 'package:yangyang/features/stroller.dart';

import 'parenting_test.dart' as fixture show Directory;

void main() {
  testWidgets('X03 从辅食观察到生活口语，练习删除不改原始记录', (t) async {
    const child = '虚构小禾', owner = '虚构甲';
    final now = DateTime.utc(2026, 12, 31);
    const trial = FoodTrial('苹果泥', '苹果', '先闻一闻');
    final saved = FoodTrial.read(trial.note)!;
    expect(saved.ate('苹果'), isTrue);
    expect(lookupFood('宝宝辅食', '蜂蜜', now), isNotNull);
    await t.pumpWidget(
      MaterialApp(
        home: Parenting(transport: fixture.Directory(), clock: () => now),
      ),
    );
    await t.pump();
    await t.enterText(find.byType(TextField), '睡眠');
    await t.pump();
    await t.tap(find.textContaining('14–17'));
    await t.pumpAndSettle();
    expect(find.textContaining('CDC'), findsOneWidget);
    await t.pumpWidget(const SizedBox.shrink());
    final stroller = Stroller([
      '甲',
      '小',
      '公交',
      '双手',
      '5',
      '61',
      '自购',
      '无',
      '转弯方便',
      '30',
    ]);
    expect(Stroller.update([], stroller, null).single.duration, '1 小时 1 分');
    final brand = '星豆';
    final card = FormulaLabel([brand, '东', '样罐', 'A', '二段', '罐底 A', ''])
        .confirm();
    expect(FormulaLabel.decode(card.encode()).checked, isTrue);
    final noise = whiteNoise().buffer.asUint8List();
    expect(noise.length, greaterThan(44));
    final recipe = recipes.firstWhere((r) => r.accepts('6个月起', '西兰花', '细泥'));
    expect(saved.ate(recipe.foods), false);
    final second = FoodTrial(recipe.name, recipe.foods, '尝了一口');
    expect(FoodTrial.read(second.note)!.ate('西兰花'), true);
    final book = FoodBook()
      ..add(['甲', brand, '东', '二段', '原味', 'A', '罐底 A', '2026-12-30'], now: now)
      ..add(['甲', '2026-12-30 12:30', '12.5', '克', '90'], now: now);
    expect(book.rows, hasLength(2));
    final game = ideas.singleWhere((p) => p.matches('3–4岁', '徒手', '生活自理'));
    expect(game.name, '洗手小鼓');
    final cards = ObjectBook([]);
    for (final (op, kind, text) in [
      ('1', 'card', trial.ingredients),
      ('2', 'heard', ''),
      ('3', 'said', '红苹果'),
    ]) {
      cards.apply({
        'op': op,
        'id': child,
        'kind': kind,
        'text': text,
        'date': '2026-12-31',
      }, owner);
    }
    final word = cards.rows.single['events'].last['text'] as String;
    expect(shelfPosition('绘本', 3, 1), '第 3 页');
    final story = Track(word, '中', 3, null, audio: base64Encode(noise));
    final selected = childQueue([story], 3, {childTrackId(story)}).single;
    expect(selected.title, '红苹果');
    final course = CourseEntry(
      language: '英语',
      textbook: selected.title,
      track: '主线',
      level: '1',
      unit: '1',
      sound: '',
      observation: '本人观察',
      revision: 1,
    );
    final resume = CourseEntry.fromJson(course.toJson());
    await t.runAsync(() async {
      final root = await Directory.systemTemp.createTemp();
      try {
        final store = SceneStore(root, owner, child);
        final draft = await store.draft();
        await draft.writeAsBytes(noise);
        await store.save('${resume.language} · ${resume.level} 级 · 跟读', draft);
        final item = (await store.history()).single;
        await store.removeAudio(item.id);
        expect((await store.history()).single.recorded, false);
        expect(item.label, isNot(contains(course.observation)));
        expect(cards.rows.single['events'].last['text'], word);
        expect(saved.observation, '先闻一闻');
      } finally {
        await root.delete(recursive: true);
      }
    });
  });
}

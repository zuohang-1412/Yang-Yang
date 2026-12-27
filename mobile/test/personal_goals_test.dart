import 'package:yangyang/features/reminders.dart' show alerts;

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/goals.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/goal.dart';

void main() {
  test('暂停、完成及恢复不改分类和进展', () {
    final goal = Goal('练习星河曲', '练习', '七段', '进行中');
    for (final status in ['已暂停', '已完成', '进行中']) {
      final next = Goal.fromJson(goal.withStatus(status).toJson());
      expect(next.status, status);
      expect(next.progress, '七段');
      expect(next.category, '练习');
    }
  });
  testWidgets('取消和保存不调用通知通道', (t) async {
    final calls = <String>[];
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(alerts, (call) async {
      calls.add(call.method);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(alerts, null));
    final repo = DelayedGoals();
    repo.response.complete([]);
    await t.pumpWidget(MaterialApp(home: Goals(repo, '豆豆')));
    await t.pumpAndSettle();
    Future<void> tap(String label) async {
      await t.pumpAndSettle();
      final target = find.text(label);
      await t.ensureVisible(target);
      await t.tap(target);
      await t.pumpAndSettle();
    }

    await tap('添加目标');
    await tap('愿望清单');
    await t.enterText(find.byType(TextField).first, '学会弹一首曲子');
    await tap('取消');
    expect(repo.saved, isNull);
    await tap('添加目标');
    await tap('愿望清单');
    await t.enterText(find.byType(TextField).first, '学会弹一首曲子');
    await tap('保存目标');
    expect(repo.saved!.single.category, '愿望清单');
    await tap('暂停');
    await tap('继续');
    await tap('完成目标');
    await tap('重新开始');
    expect(calls, isEmpty);
  });
  for (final scope in [
    IdentityRepository.sessionRevision,
    IdentityRepository.receiptScope,
  ]) {
    final name = scope == IdentityRepository.sessionRevision ? '换号' : '换家';
    testWidgets('$name后丢弃迟到的本人目标', (t) async {
      final repo = DelayedGoals();
      await t.pumpWidget(MaterialApp(home: Goals(repo, '豆豆')));
      scope.value++;
      repo.response.complete([Goal('练习星河曲', '练习', '七段', '进行中')]);
      await t.pumpAndSettle();
      expect(find.textContaining('视角已变化'), findsOneWidget);
      expect(find.text('练习星河曲'), findsNothing);
      expect(find.text('七段'), findsNothing);
    });
    testWidgets('$name清除编辑内容', (t) async {
      final repo = DelayedGoals();
      repo.response.complete([Goal('练习星河曲', '练习', '七段', '进行中')]);
      await t.pumpWidget(MaterialApp(home: Goals(repo, '豆豆')));
      await t.pumpAndSettle();
      await t.tap(find.text('修改'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField).first, '新标题');
      scope.value++;
      await t.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
      expect(find.text('新标题'), findsNothing);
      expect(find.text('七段'), findsNothing);
    });
  }
}

class DelayedGoals extends Fake implements IdentityRepository {
  List<Goal>? saved;
  final response = Completer<List<Goal>>();
  @override
  Future<List<Goal>> personalGoals(
    String owner,
    int revision,
    int scope, {
    List<Goal>? previous,
    List<Goal>? save,
  }) {
    if (save != null) saved = save;
    return saved == null ? response.future : Future.value(saved!);
  }
}

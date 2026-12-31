import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/features/identity/presentation/moderation.dart';

class _Reader extends Fake implements IdentityRepository {
  Completer<ModerationView> reply = Completer();
  @override
  Future<T> authenticatedOwner<T>(
    String owner,
    Future<T> Function(ApiClient, String) operation,
  ) async => (await reply.future) as T;
  void show(bool visible) {
    reply.complete(
      ModerationView(
        entries: const [],
        key: 'R7',
        content: visible ? '样本正文' : '',
        history: '',
        actions: '',
        version: visible ? 1 : 2,
        role: '成员',
        status: visible ? '可访问' : '不可访问',
      ),
    );
  }
}

void main() {
  testWidgets('已打开页面重新核对立即清屏，撤回、断网和换号迟到响应均不能回填', (t) async {
    final repo = _Reader()..show(true);
    await t.pumpWidget(MaterialApp(home: ModerationPage('本人', repo)));
    await t.pumpAndSettle();
    final content = find.text('样本正文');
    Future<void> refresh() async {
      repo.reply = Completer();
      await t.tap(find.text('重新核对'));
      await t.pump();
      expect(content, findsNothing);
    }

    expect(content, findsOneWidget);
    await refresh();
    repo.show(false);
    await t.pumpAndSettle();
    expect(find.text('当前不可访问'), findsOneWidget);
    await refresh();
    repo.show(true);
    await t.pumpAndSettle();
    expect(content, findsOneWidget);
    await refresh();
    repo.reply.completeError(StateError('断网'));
    await t.pumpAndSettle();
    expect(content, findsNothing);
    expect(find.textContaining('结果未确认'), findsOneWidget);
    await refresh();
    IdentityRepository.sessionRevision.value++;
    repo.show(true);
    await t.pumpAndSettle();
    expect(content, findsNothing);
  });
}

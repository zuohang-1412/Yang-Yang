import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/features/shared_review.dart';

class _Repo extends Fake implements IdentityRepository, Transport {
  bool change = false;
  int writes = 0;
  @override
  Future<T> authenticated<T>(
    Future<T> Function(ApiClient, String) request,
  ) async {
    if (change) IdentityRepository.sessionRevision.value++;
    return request(ApiClient(this), 'fixture');
  }

  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (method == 'POST') writes++;
    if (path.endsWith('/expenses')) {
      return const ExpenseBooks(
        recipients: [],
        shares: [],
        received: [],
        books: [],
      ).toJson();
    }
    return const SharedReview(
      groups: [
        ReviewGroup(
          relation: 'relation-1',
          family: 'home',
          ended: true,
          transferable: true,
          remaining: '0',
          items: [
            ReviewItem(
              item: 'task',
              title: '送书',
              dueMs: 0,
              received: false,
              state: 'open',
              revision: 0,
            ),
          ],
        ),
        ReviewGroup(
          relation: 'relation-2',
          family: 'elsewhere',
          ended: false,
          transferable: true,
          remaining: '7',
          items: [],
        ),
      ],
    ).toJson();
  }
}

void main() {
  testWidgets('只核对选中的家，令牌读取中换号不能替新账号提交', (t) async {
    final repo = _Repo();
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(body: ReviewLink(repo, family: 'home')),
      ),
    );
    await t.tap(find.text('核对共同账与未完事项'));
    await t.pumpAndSettle();
    expect(find.textContaining('0 次'), findsOneWidget);
    expect(find.textContaining('7 次'), findsNothing);
    repo.change = true;
    await t.ensureVisible(find.text('自己保留'));
    await t.tap(find.text('自己保留'));
    await t.pumpAndSettle();
    expect(find.textContaining('送书'), findsNothing);
    expect(repo.writes, 0);
  });
}

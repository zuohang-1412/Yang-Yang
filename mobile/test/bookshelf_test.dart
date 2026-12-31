import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/bookshelf.dart';

class _Repo extends Fake implements IdentityRepository {
  final replies = <Completer<ShelfBoard>>[];
  @override
  Future<T> authenticatedOwner<T>(
    String owner,
    Future<T> Function(ApiClient, String) operation,
  ) async {
    final reply = Completer<ShelfBoard>();
    replies.add(reply);
    return await reply.future as T;
  }
}

void main() {
  testWidgets('撤权刷新先返回，旧请求迟到不能重显，断网清屏后重连仍无书目', (t) async {
    final repo = _Repo();
    const contacts = [
      ShelfContact(owner: 'a', reader: 'b', home: '家', name: '甲'),
    ];
    const old = ShelfBoard(
      contacts: contacts,
      books: [
        ShelfItem(
          book: '1',
          revision: 1,
          owner: 'b',
          mine: false,
          reader: '',
          subject: '星',
          title: '小岛',
          language: '中文',
          level: 'A',
          edition: '一',
          medium: '绘本',
          chapter: '山',
          position: 4,
          solo: 1,
          joint: 1,
          questions: '',
        ),
      ],
    );
    const empty = ShelfBoard(contacts: contacts, books: []);
    await t.pumpWidget(MaterialApp(home: Bookshelf(repo, 'x')));
    repo.replies.first.complete(old);
    await t.pumpAndSettle();
    expect(find.textContaining('小岛'), findsOneWidget);
    await t.pump(const Duration(seconds: 2));
    final delayed = repo.replies.last;
    await t.tap(find.byTooltip('刷新书架'));
    repo.replies.last.complete(empty);
    await t.pumpAndSettle();
    delayed.complete(old);
    await t.pumpAndSettle();
    expect(find.textContaining('小岛'), findsNothing);
    await t.tap(find.byTooltip('刷新书架'));
    repo.replies.last.complete(old);
    await t.pumpAndSettle();
    expect(find.textContaining('小岛'), findsOneWidget);
    await t.pump(const Duration(seconds: 2));
    repo.replies.last.completeError(StateError('offline'));
    await t.pumpAndSettle();
    expect(find.textContaining('小岛'), findsNothing);
    await t.tap(find.byTooltip('刷新书架'));
    repo.replies.last.complete(empty);
    await t.pumpAndSettle();
    expect(find.text('暂无书目'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });
  test('未读与音频零秒、页码分开', () {
    expect(shelfPosition('音频', 0, 0), '未读');
    expect(shelfPosition('音频', 0, 1), '0:00');
    expect(shelfPosition('音频', 123, 1), '2:03');
    expect(shelfPosition('绘本', 3, 1), '第 3 页');
  });
}

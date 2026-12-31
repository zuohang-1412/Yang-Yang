import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/family_groups.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Link extends Transport {
  bool allowed = true;
  bool offline = false, closed = false;
  int stops = 0;
  Completer<void>? hold;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    expect(body!['family'], 'home');
    if (offline) throw const ApiFailure('network');
    if (closed) {
      if (body['action'] == 'stop_sharing') stops++;
      return const GroupBoard(
        stopToken: 'snapshot',
        people: [],
        sources: [],
        groups: [],
        received: [],
      ).toJson();
    }
    if (path.endsWith('/image')) {
      await hold?.future;
      return {
        'image': 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      };
    }
    return GroupBoard(
      people: const [],
      sources: const [],
      groups: const [
        RelativeGroup(side: '我的父母', revision: 1, people: [], shared: []),
      ],
      received: [
        if (allowed)
          const GroupTicket(
            ticket: 'grant',
            reader: '',
            label: '',
            album: '旅行',
          ),
      ],
    ).toJson();
  }
}

class _Repo extends Fake implements IdentityRepository {
  final link = _Link();
  @override
  Future<T> authenticated<T>(Future<T> Function(ApiClient, String) request) =>
      request(ApiClient(link), 'fixture');
}

void main() {
  testWidgets('网络失败不显示停止操作，明确关闭后可取消，切家作废确认', (t) async {
    final repo = _Repo();
    repo.link.offline = true;
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpWidget(
      ProviderScope(
        overrides: [identityProvider.overrideWithValue(repo)],
        child: const MaterialApp(
          home: Scaffold(body: FamilyGroupsButton('home')),
        ),
      ),
    );
    await t.tap(find.text('亲友空间'));
    await t.pumpAndSettle();
    final stop = find.text('停止本人的亲友分享');
    expect(stop, findsNothing);
    repo.link.offline = false;
    repo.link.closed = true;
    await t.tap(find.text('重新核对'));
    await t.pumpAndSettle();
    await t.tap(stop);
    await t.pumpAndSettle();
    await t.tap(find.text('取消'));
    await t.pumpAndSettle();
    await t.tap(stop);
    await t.pumpAndSettle();
    IdentityRepository.receiptScope.value++;
    await t.tap(find.text('确认停止'));
    await t.pumpAndSettle();
    expect(repo.link.stops, 0);
    expect(stop, findsNothing);
    await t.pumpWidget(const SizedBox.shrink());
  });
  for (final mode in ['撤权', '换号', '切家']) {
    testWidgets('亲友空间$mode 后丢弃图片及迟到响应', (t) async {
      final repo = _Repo();
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpWidget(
        ProviderScope(
          overrides: [identityProvider.overrideWithValue(repo)],
          child: const MaterialApp(
            home: Scaffold(body: FamilyGroupsButton('home')),
          ),
        ),
      );
      await t.tap(find.text('亲友空间'));
      await t.pumpAndSettle();
      if (mode != '撤权') repo.link.hold = Completer<void>();
      await t.tap(find.text('查看旅行'));
      await t.pump();
      if (mode == '撤权') {
        expect(find.byType(Image), findsOneWidget);
        final provider =
            t.widget<Image>(find.byType(Image)).image as MemoryImage;
        repo.link.allowed = false;
        await t.pump(const Duration(seconds: 4));
        await t.pump();
        expect(find.text('分享已停止'), findsOneWidget);
        expect(imageCache.containsKey(provider), isFalse);
      } else {
        (mode == '换号'
                ? IdentityRepository.sessionRevision
                : IdentityRepository.receiptScope)
            .value++;
        repo.link.hold!.complete();
        await t.pumpAndSettle();
        expect(find.text('请重新核对身份与家庭'), findsOneWidget);
      }
      expect(find.byType(Image), findsNothing);
      await t.pumpWidget(const SizedBox.shrink());
    });
  }
}

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/family/presentation/home_view_panel.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Repo implements IdentityRepository {
  _Repo(this.link);
  final _Link link;
  @override
  Future<T> authenticated<T>(Future<T> Function(ApiClient, String) request) =>
      request(ApiClient(link), 'session');
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Link extends Transport {
  bool revoked = false;
  bool offline = false;
  String? delay;
  final gate = Completer<void>();
  int held = 0;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) throw const ApiFailure('network');
    final home = body!['family'];
    final data = path.endsWith('home-view')
        ? HomeView(
            family: home,
            member: home,
            owner: 'YY',
            profileNumber: 'P1',
            letters: home == 'old' && !revoked
                ? [const HomeLetter(text: '原家标题')]
                : [],
            photos: home == 'old' && !revoked
                ? [
                    const PhotoInfo(
                      asset: 'picture',
                      sender: 'parent',
                      target: 'device',
                      recipient: 'old',
                      version: 1,
                      access: 'original',
                      size: 1,
                      digest: '4bf5122f344554c53bde2ebb8cd2b7e3d1600ad631c385a5d7cce23c7785459a',
                    ),
                  ]
                : [],
            expenses: home == 'new' && !revoked
                ? [const ExpenseUse(label: '餐桌', cents: 26850)]
                : [],
          ).toJson()
        : PhotoFile(
            data: base64Encode([1]),
            digest: '4bf5122f344554c53bde2ebb8cd2b7e3d1600ad631c385a5d7cce23c7785459a',
            size: 1,
          ).toJson();
    if (delay != null && path.endsWith(delay!)) {
      delay = null;
      held++;
      await gate.future;
    }
    return data;
  }
}

void main() {
  const label = '核对并查看本家家书、相册和账本';
  for (final source in ['old', 'new']) {
    testWidgets('$source 快速往返且撤权，首个响应迟到', (t) async {
      final link = _Link()..delay = 'home-view';
      final repo = _Repo(link);
      Future<void> choose(String name) async {
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: HomeViewPanel(
                LocalFamily(
                  familyId: name,
                  member: name,
                  name: name,
                  names: '',
                ),
                'YY',
                repo,
                key: ValueKey(name),
              ),
            ),
          ),
        );
        await t.tap(find.text(label));
        await t.pump();
      }

      await choose(source);
      expect(link.held, 1);
      link.revoked = true;
      await choose(source == 'old' ? 'new' : 'old');
      await choose(source);
      link.gate.complete();
      await t.pumpAndSettle();
      expect(find.text('本家暂无可查看的内容'), findsOneWidget);
      expect(find.text('原家标题'), findsNothing);
      expect(find.byType(Image), findsNothing);
      expect(find.textContaining('268.50'), findsNothing);
      await t.pumpWidget(const SizedBox.shrink());
    });
  }
  testWidgets('图片返回前撤权，复核失败不发布旧标题和图像', (t) async {
    final link = _Link()..delay = '/read';
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HomeViewPanel(
            const LocalFamily(
              familyId: 'old',
              member: 'old',
              name: '',
              names: '',
            ),
            'YY',
            _Repo(link),
          ),
        ),
      ),
    );
    await t.tap(find.text(label));
    await t.pump();
    expect(link.held, 1);
    link.revoked = true;
    link.gate.complete();
    await t.pumpAndSettle();
    expect(find.textContaining('未能核对'), findsOneWidget);
    expect(find.byType(Image), findsNothing);
    expect(find.text('原家标题'), findsNothing);
  });
}

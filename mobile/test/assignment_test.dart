import 'package:yangyang/api/transport.dart';

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/features/todo.dart';

class LostReply extends Fake implements Transport {
  int sends = 0;
  AssignedTodo? saved;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (method == 'POST') {
      sends++;
      saved = AssignedTodo(
        requestId: 'one',
        todo: body!['todo'] as String,
        title: '取件',
        incoming: false,
        name: '阿远',
        accepted: false,
      );
      throw const ApiFailure('network');
    }
    return TodoBoard(
      people: const [Candidate(ref: 'peer', name: '阿远')],
      items: [?saved],
    ).toJson();
  }
}

class OfflineRepo extends Fake implements IdentityRepository {
  final transport = LostReply();
  bool fail = false;
  bool eligible = true;
  @override
  Future<T> authenticated<T>(
    Future<T> Function(ApiClient, String) request,
  ) async {
    if (fail) throw const SocketException('offline');
    if (eligible) return request(ApiClient(transport), 'token');
    return TodoBoard(
      people: [if (eligible) const Candidate(ref: 'peer', name: '阿远')],
      items: const [],
    ) as T;
  }
}

void main() {
  testWidgets('响应丢失后只能重试原申请，资格失效不恢复未指派', (t) async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (call) async => dir.path,
    );
    FlutterSecureStorage.setMockInitialValues({});
    final repo = OfflineRepo();
    await todoRows('禾', append: '取件', verify: () async => true);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: Todos(owner: '禾', repo: repo, verify: () async => true),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    Future<void> tap(String text) async {
      await t.tap(find.text(text));
      await t.pumpAndSettle();
    }

    await tap('开启本次指派同步');
    await tap('指派负责人');
    repo.fail = true;
    await tap('发送申请给 阿远');
    expect((await todoRows('禾')).single.state, 'retry:peer');
    repo.fail = false;
    await tap('开启本次指派同步');
    expect(find.text('重试原申请给 阿远'), findsOneWidget);
    await tap('重试原申请给 阿远');
    expect(repo.transport.sends, 1);
    await tap('开启本次指派同步');
    expect(find.text('取件 · 待确认 · 阿远'), findsOneWidget);
    expect(find.textContaining('重试原申请'), findsNothing);
    expect(repo.transport.sends, 1);
    expect((await todoRows('禾')).single.state, 'sent');
    repo.eligible = false;
    await tap('刷新指派');
    expect(find.text('指派负责人'), findsNothing);
    expect(find.textContaining('申请暂不可见'), findsOneWidget);
    expect(find.textContaining('重试原申请'), findsNothing);
  });
}

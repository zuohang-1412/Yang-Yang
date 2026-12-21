import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/diary.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Spaces extends Transport {
  final board = Completer<Map<String, dynamic>>();
  bool requested = false;
  bool next = false;
  final lateReply = Completer<Map<String, dynamic>>();
  int calls = 0;
  Map<String, dynamic> response(String name) => {
    'items': [
      {
        'familyId': '12345678-1234',
        'member': name,
        'name': name,
        'names': name,
      },
    ],
  };
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (path == '/v1/life') {
      requested = true;
      return board.future;
    }
    expect(path, '/v1/spaces');
    if (next) {
      return {
        'items': [
          {
            'familyId': '87654321-9999',
            'member': '乙',
            'name': '乙',
            'names': '乙',
          },
        ],
      };
    }
    if (++calls == 2) return lateReply.future;
    return response(token!);
  }
}

void main() {
  testWidgets('换号后旧家二次核验迟到不能覆盖新家', (t) async {
    final root = Directory.systemTemp.createTempSync();
    addTearDown(() => root.deleteSync(recursive: true));
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (call) async => root.path,
    );
    final transport = _Spaces();
    final repo = IdentityRepository(
      ApiClient(transport),
      const FlutterSecureStorage(),
    );
    Future<void> choose(String name) async {
      FlutterSecureStorage.setMockInitialValues({
        IdentityRepository.sessionKey: name,
        IdentityRepository.bindingKey:
            '${sha256.convert(utf8.encode(name))}:$name',
      });
      await t.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [identityProvider.overrideWithValue(repo)],
          child: const MaterialApp(home: Diary(pickFamily: true)),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.text('$name · 12345678'));
      await t.pumpAndSettle();
    }

    Future<void> waitForDirectory(String label) async {
      for (
        int i = 0;
        i < 50 && find.textContaining(label).evaluate().isEmpty;
        i++
      ) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await t.pumpAndSettle();
      }
    }

    await choose('旧家');
    expect(transport.calls, 2);
    IdentityRepository.sessionRevision.value++;
    await choose('新家');
    transport.lateReply.complete(transport.response('旧家'));
    await t.pumpAndSettle();
    expect(find.textContaining('旧家'), findsNothing);
    await waitForDirectory('当前家庭 · 新家');
    expect(find.textContaining('当前家庭 · 新家'), findsOneWidget);
    await t.tap(find.text('联网核对同步文字'));
    await t.pumpAndSettle();
    expect(transport.requested, isTrue);
    transport.next = true;
    await t.tap(find.textContaining('切换家庭'));
    await t.pumpAndSettle();
    await t.tap(find.text('乙 · 87654321'));
    await t.pumpAndSettle();
    await waitForDirectory('当前家庭 · 乙');
    expect(find.textContaining('当前家庭 · 乙'), findsOneWidget);
    transport.board.complete({'items': [], 'scopes': []});
    await t.pumpAndSettle();
    expect(find.text('生活内容同步'), findsNothing);
    expect(find.textContaining('当前家庭 · 乙'), findsOneWidget);
  });
}

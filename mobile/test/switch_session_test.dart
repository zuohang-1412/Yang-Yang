import 'package:yangyang/features/anniversary.dart';
import 'package:yangyang/features/account_storage.dart';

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
  final lateCouple = Completer<Map<String, dynamic>>();
  bool opening = false;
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
    if (path == '/v1/photos/couple/list') {
      return {
        'relation': 'relationship',
        'contacts': [],
        'ended': false,
        'here': 'this-device',
        'devices': [],
        'items': [
          {
            'asset': 'photo',
            'sender': '甲',
            'recipient': '乙',
            'target': 'this-device',
            'version': 1,
            'access': 'preview',
            'digest': 'test',
            'size': 1,
          },
        ],
      };
    }
    if (path == '/v1/photos/couple/read') {
      opening = true;
      return lateCouple.future;
    }
    if (path == '/v1/life') {
      requested = true;
      return board.future;
    }
    if (path == '/v1/personal-archive') throw const ApiFailure('network');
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
  testWidgets('账号版拒绝前一个令牌的迟到回执，新会话可用', (t) async {
    final transport = _Spaces();
    final repo = IdentityRepository(
      ApiClient(transport),
      const FlutterSecureStorage(),
    );
    void bind(String name) => FlutterSecureStorage.setMockInitialValues({
      IdentityRepository.sessionKey: name,
      IdentityRepository.bindingKey:
          '${sha256.convert(utf8.encode(name))}:$name',
    });
    bind('旧家');
    final started = Completer<void>();
    final delayed = repo.authenticatedOwner('旧家', (api, token) {
      expect(token, '旧家');
      started.complete();
      return transport.board.future;
    });
    await started.future;
    final rejected = expectLater(
      delayed,
      throwsA(
        isA<ApiFailure>().having((e) => e.code, 'code', 'session_changed'),
      ),
    );
    IdentityRepository.sessionRevision.value++;
    bind('新家');
    transport.board.complete({'title': '豆苗日记', 'photo': '旧图'});
    await rejected;
    expect(
      await repo.authenticatedOwner('新家', (_, token) async => token),
      '新家',
    );
  }, skip: !serverRecordsEnabled);
  testWidgets('本机版分享家庭仅在本次有效，换号后迟到的影像与文字结果不回显', (t) async {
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
    Future<void> choose(String name, {bool openPhotos = true}) async {
      final prefix = 'anniversary.${sha256.convert(utf8.encode(name))}';
      FlutterSecureStorage.setMockInitialValues({
        '$prefix.相识': '2020-01-01',
        '$prefix.lead.相识': '3',
        IdentityRepository.sessionKey: name,
        IdentityRepository.bindingKey:
            '${sha256.convert(utf8.encode(name))}:$name',
      });
      await t.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [identityProvider.overrideWithValue(repo)],
          child: const MaterialApp(home: Diary(initialView: DiaryView.history)),
        ),
      );
      await t.pumpAndSettle();
      expect(find.textContaining('切换家庭'), findsNothing);
      if (!openPhotos) return;
      await t.tap(find.byTooltip('更多时光选项'));
      await t.pumpAndSettle();
      await t.tap(find.text('同步照片'));
      await t.pumpAndSettle();
      expect(find.text('$name · 12345678'), findsOneWidget);
      if (name == '新家') {
        await t.tap(find.text('取消'));
      } else {
        await t.tap(find.text('$name · 12345678'));
      }
      await t.pumpAndSettle();
    }

    await choose('旧家');
    expect(transport.calls, 2);
    IdentityRepository.sessionRevision.value++;
    await choose('新家');
    transport.lateReply.complete(transport.response('旧家'));
    await t.pumpAndSettle();
    expect(find.textContaining('旧家'), findsNothing);
    expect(find.textContaining('当前家庭'), findsNothing);
    await t.tap(find.byTooltip('更多时光选项'));
    await t.pumpAndSettle();
    await t.tap(find.text('分享接收设置'));
    await t.pumpAndSettle();
    expect(transport.requested, isTrue);
    Future<void> checkPersonal() async {
      final owner = await repo.diaryOwner();
      expect(owner, '新家');
      expect(await dueAnniversaries(owner!, DateTime(2026, 12, 30)), {
        'anniversary:相识:2027-01-01',
      });
    }

    await checkPersonal();
    IdentityRepository.sessionRevision.value++;
    await t.pumpAndSettle();
    transport.board.complete({'items': [], 'scopes': []});
    await t.pumpAndSettle();
    expect(find.text('分享接收设置'), findsNothing);
    expect(find.textContaining('当前家庭'), findsNothing);
    await choose('另一个账号', openPhotos: false);
    transport.next = true;
    await t.tap(find.byTooltip('更多时光选项'));
    await t.pumpAndSettle();
    await t.tap(find.text('两个人的合影'));
    await t.pumpAndSettle();
    await t.tap(find.text('乙 · 87654321'));
    await t.pumpAndSettle();
    await t.tap(find.text('打开伴侣合影'));
    await t.pumpAndSettle();
    expect(transport.opening, isTrue);
    IdentityRepository.sessionRevision.value++;
    await t.pumpAndSettle();
    expect(find.text('合影已隐藏'), findsOneWidget);
    expect(find.text('打开伴侣合影'), findsNothing);
    transport.lateCouple.completeError(const ApiFailure('network'));
    await t.pumpAndSettle();
    expect(find.text('合影已隐藏'), findsOneWidget);
    expect(find.byType(RawImage), findsNothing);
  }, skip: serverRecordsEnabled);
}

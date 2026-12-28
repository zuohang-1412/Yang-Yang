import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';

import 'dart:async';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/family/presentation/notes.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Service extends Transport {
  String? failure;
  bool withdrawn = false;
  Completer<void>? delay;
  final sends = <String>[];
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (path.endsWith('/spaces')) {
      return {
        'items': [
          {'familyId': 'home', 'member': 'self', 'name': '家', 'names': '我和雨'},
        ],
      };
    }
    if (path.endsWith('/wedding')) {
      return {
        'familyId': 'home',
        'relation': 'pair',
        'revision': 0,
        'partnerId': 'peer',
        'partnerRef': 'other',
        'rosterVersion': 1,
        'label': '雨',
        'status': 'empty',
        'myDay': '',
      };
    }

    if (body?['action'] == 'send') sends.add(body!['ref'] as String);
    if (failure != null) throw ApiFailure(failure!);
    final result = {
      'audio': '',
      'items': [
        {
          'ref': 'old',
          'mine': false,
          'reply': '',
          'kind': withdrawn ? 'withdrawn' : 'text',
          'value': withdrawn ? '' : '虚构海边',
        },
      ],
    };
    final hold = delay;
    delay = null;
    if (hold != null) await hold.future;
    return result;
  }
}

void main() {
  late IdentityRepository repo;
  late _Service api;
  Future<void> open(WidgetTester t) async {
    FlutterSecureStorage.setMockInitialValues({
      IdentityRepository.sessionKey: 'test',
    });
    api = _Service();
    addTearDown(api.close);
    repo = IdentityRepository(ApiClient(api), const FlutterSecureStorage());
    await t.pumpWidget(
      MaterialApp(
        home: NotesPage(
          'home',
          const Profile(yangyangId: 'peer', nickname: '雨'),
          repo,
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('虚构海边'), findsOneWidget);
  }

  for (final reason in ['partner_unavailable', 'signOut', 'retry']) {
    testWidgets('临时故障保留原编号，$reason', (t) async {
      await open(t);
      final key = await repo.noteQueueKey('home');
      api.failure = 'service_error';
      await t.tap(find.text('🌙'));
      await t.pumpAndSettle();
      final queued = await repo.pendingNote(key);
      expect(queued?.ref, api.sends.single);
      api.failure = null;
      if (reason == 'signOut') {
        await repo.signOut();
      } else {
        if (reason != 'retry') api.failure = reason;
        await t.tap(find.text('刷新留言'));
        await t.pumpAndSettle();
        if (reason == 'retry') {
          await t.tap(find.text('重试原留言'));
          await t.pumpAndSettle();
          expect(api.sends, [queued!.ref, queued.ref]);
        }
      }
      expect(await repo.pendingNote(key), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }
  testWidgets('切换会话后丢弃迟到正文', (t) async {
    await open(t);
    final hold = Completer<void>();
    api.delay = hold;
    await t.tap(find.text('刷新留言'));
    await t.pump();
    IdentityRepository.sessionRevision.value++;
    hold.complete();
    await t.pumpAndSettle();
    expect(find.text('虚构海边'), findsNothing);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets('选择文件时引用被撤回不改成独立发送', (t) async {
    await open(t);
    final file = Completer<XFile?>();
    notePicker = () => file.future;
    addTearDown(() => notePicker = null);
    await t.ensureVisible(find.text('回复'));
    await t.tap(find.text('回复'));
    await t.pumpAndSettle();
    await t.ensureVisible(find.text('选择并发送语音'));
    await t.tap(find.text('选择并发送语音'));
    await t.pump();
    api.withdrawn = true;
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    expect(find.text('虚构海边'), findsNothing);
    file.complete(XFile.fromData(Uint8List(44), name: 'test.wav'));
    await t.pumpAndSettle();
    expect(api.sends, isEmpty);
    await t.pumpWidget(const SizedBox());
  });
}

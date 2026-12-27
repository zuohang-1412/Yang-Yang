import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';
import 'package:yangyang/api/client.g.dart' hide Archive;
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/chat_service.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/features/memory_search.dart';

class _Loop extends http.BaseClient {
  _Loop(this.port);
  final int port;
  final local = http.Client();
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    if (request.url != silicon.endpoint) throw StateError("endpoint");
    return local.send(
      http.Request(
          request.method,
          Uri.http('127.0.0.1:$port', request.url.path),
        )
        ..followRedirects = false
        ..headers.addAll(request.headers)
        ..bodyBytes = (request as http.Request).bodyBytes,
    );
  }

  @override
  void close() => local.close();
}

class _Link extends Transport {
  bool offline = false;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) {
    if (offline) throw const ApiFailure('network');
    return super.send(method, path, body: body, token: token);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('检索仅限本人和所选家，回环核验成人请求与撤权', (t) async {
    const n = int.fromEnvironment('YY_FIXTURE');
    expect(n, inInclusiveRange(1000, 9997));
    expect(serverRecordsEnabled, isTrue);
    expect(Uri.parse(Transport.origin).host, '127.0.0.1');
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    final link = _Link();
    addTearDown(link.close);
    final repo = IdentityRepository(
      ApiClient(link),
      const FlutterSecureStorage(
        iOptions: IOSOptions(
          accessibility: KeychainAccessibility.unlocked_this_device,
        ),
      ),
    );
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final requests = <Map>[];
    final delayed = Completer<void>();
    server.listen((r) async {
      expectSync(r.method, 'POST');
      expectSync(r.uri.path, silicon.endpoint.path);
      requests.add(jsonDecode(await utf8.decodeStream(r)));
      final count = requests.length;
      if (count == 3) await delayed.future;
      r.response.write(
        jsonEncode({
          'choices': [
            {
              'message': {'content': count == 2 ? '未授权标题 99 条' : '慢跑、晨跑'},
            },
          ],
        }),
      );
      await r.response.close();
    });
    http.Client client() => _Loop(server.port);
    Future<void> settle() async {
      for (var i = 0; i < 120; i++) {
        await t.pump(const Duration(milliseconds: 100));
        if (find.text('正在核对…').evaluate().isEmpty) break;
      }
      await t.pumpAndSettle();
    }

    Future<void> tap(Finder f, {bool wait = true}) async {
      expect(
        f,
        findsWidgets,
        reason: t
            .widgetList<Text>(find.byType(Text))
            .map((e) => e.data)
            .join(','),
      );
      await t.ensureVisible(f.first);
      await t.pumpAndSettle();
      await t.tap(f.first);
      if (wait) await settle();
    }

    Future<void> hit(String s) => tap(find.text(s));
    Future<void> search(String s) async {
      await t.enterText(find.byType(TextField), s);
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle();
      await hit('本机查找');
    }

    Future<void> open() async {
      final owner = (await repo.diaryOwner())!;
      await t.pumpWidget(
        MaterialApp(home: MemorySearch(repo, owner, client, key: UniqueKey())),
      );
      await settle();
    }

    Future<void> login(int number) async {
      await repo.login('1390000$number', 'fictional-test-$number');
      await repo.authenticated((a, t) async {
        final d = await a.deviceBoard(t);
        if (!d.here.trusted) {
          expect(
            (await a.approveDevice(
              DeviceApproval(
                password: 'fictional-test-$number',
                recover: true,
                code: d.here.code,
              ),
              t,
            )).trusted,
            isTrue,
          );
        }
      });
    }

    Future<void> write(String body) async {
      final owner = (await repo.diaryOwner())!;
      await diaryRows(
        owner,
        append: {
          'author': owner,
          'body': body,
          'kind': '日记',
          'subject': '自己',
          'time': '2026-12-23T09:00:00',
          'date': false,
          'backup': false,
        },
      );
    }

    Future<void> trust(String mode) => repo.authenticated((a, t) async {
      await link.send('POST', '/fixture/$mode', token: t);
    });
    const child = '蓝色小船秘密';
    if (!const bool.fromEnvironment('READ_BACK')) {
      await login(n + 2);
      await write(child);
    } else {
      expect(await repo.restore(), isNotNull);
    }
    await open();
    await search('小船秘密');
    await tap(find.textContaining(child));
    expect(find.textContaining('原文 ·'), findsOneWidget);
    await search('没有匹配');
    expect(find.text('跑步'), findsNothing);
    expect(requests, isEmpty);
    if (!const bool.fromEnvironment('READ_BACK')) return;
    await repo.signOut();
    await settle();
    expect(find.textContaining(child), findsNothing);
    await login(n);
    const mixed = '晨跑时带孩子去小树林';
    await write(mixed);
    await open();
    await search('小船秘密');
    expect(find.textContaining(child), findsNothing);
    expect(find.textContaining('没有可靠记录'), findsOneWidget);
    await search('2026-12-23');
    await tap(find.textContaining(mixed));
    expect(find.text('跑步'), findsNothing);
    await tap(find.textContaining('另一家 ·'));
    await search('成长');
    expect(find.byType(ListTile), findsNothing);
    await tap(
      find.byWidgetPredicate(
        (w) => w is ChoiceChip && !w.selected && (w.label as Text).data != '本人',
      ),
    );
    await search('成长');
    expect(find.byType(ListTile), findsWidgets);
    await trust('off');
    await tap(find.byType(ListTile));
    expect(find.textContaining('无法核对'), findsOneWidget);
    expect(find.byType(ListTile), findsNothing);
    await trust('on');
    await open();
    await search('晨跑');
    link.offline = true;
    await tap(find.textContaining(mixed));
    expect(find.textContaining(mixed), findsNothing);
    link.offline = false;
    final owner = (await repo.diaryOwner())!;
    final c = ChatConnection(repo, owner, client);
    await c.configure(
      silicon.recommended,
      const Uuid().v4(),
      adultConsent: true,
    );
    addTearDown(() async {
      await c.erase();
      c.close();
    });
    await open();
    await search('自由词儿童隐私');
    await hit('跑步');
    await hit('取消');
    expect(requests, isEmpty);
    await hit('跑步');
    await trust('off');
    await hit('确认仅发送本次活动');
    expect(requests, isEmpty);
    await trust('on');
    await open();
    await search('自由词儿童隐私');
    await hit('跑步');
    await hit('确认仅发送本次活动');
    expect(
      requests,
      hasLength(1),
      reason: t
          .widgetList<Text>(find.byType(Text))
          .map((e) => e.data)
          .join(","),
    );
    expect(requests.single, {
      'model': silicon.recommended,
      'stream': false,
      'max_tokens': 1024,
      'enable_thinking': false,
      'messages': [
        {
          'role': 'user',
          'content': '成人本人活动：跑步。请从慢跑、晨跑、夜跑、长跑、马拉松中选一到三个最有用的往事检索词，只用顿号分隔。',
        },
      ],
    });
    await hit('晨跑');
    await tap(find.textContaining(mixed));
    expect(find.textContaining('原文 ·'), findsOneWidget);
    await search('自由词');
    await hit('跑步');
    await hit('确认仅发送本次活动');
    expect(find.textContaining('未授权标题'), findsNothing);
    expect(find.textContaining('没有可靠建议'), findsOneWidget);
    await hit('跑步');
    await tap(find.text('确认仅发送本次活动'), wait: false);
    for (var i = 0; i < 100 && requests.length < 3; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(requests.length, 3);
    await trust('off');
    delayed.complete();
    await settle();
    expect(find.text('慢跑'), findsNothing);
    expect(find.textContaining('无法核对'), findsOneWidget);
    await trust('on');
  });
}

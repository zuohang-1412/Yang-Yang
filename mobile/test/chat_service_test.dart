import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/assistant.dart';
import 'package:yangyang/features/chat_service.dart';
import 'package:yangyang/features/chat_settings.dart';
import 'package:yangyang/features/chat_vault.dart' show ChatVault;
import 'package:yangyang/features/identity/data/identity_repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const owner = 'YY0000000001', model = 'deepseek-ai/DeepSeek-V4.1-Flash';
  const fake = 'sk-unit-fake-12345';
  const question = '用两句话写一场春雨', reply = '春雨轻落。花开了。', next = '把第二句改成问句';
  late IdentityRepository repo;
  late ChatConnection connection;
  late bool eligible;
  bool offline = false;
  int checks = 0;
  late String currentOwner;
  late int status;
  late List<Request> requests;
  Completer<void>? gate, authGate;
  Map body(Request request) =>
      jsonDecode(utf8.decode(request.bodyBytes)) as Map;
  MockClient createClient() => MockClient((request) async {
    requests.add(request);
    await gate?.future;
    return Response.bytes(
      utf8.encode(
        jsonEncode(
          status == 200
              ? {
                  'choices': [
                    {
                      'message': {'content': reply},
                    },
                  ],
                }
              : {'error': fake},
        ),
      ),
      status,
    );
  });
  Future<ChatChoice> configure({bool test = false}) =>
      connection.configure(model, fake, adultConsent: true, test: test);
  setUp(() {
    offline = false;
    checks = 0;
    eligible = true;
    currentOwner = owner;
    status = 200;
    requests = [];
    gate = null;
    authGate = null;
    FlutterSecureStorage.setMockInitialValues({
      IdentityRepository.sessionKey: 'fixture',
      IdentityRepository.bindingKey:
          '${sha256.convert(utf8.encode("fixture"))}:$owner',
    });
    final local = MockClient((request) async {
      expect(request.url.path, '/v1/me/chat-eligibility');
      checks++;
      await authGate?.future;
      for (final value in [fake, model, question, 'Other/Chat']) {
        expect(request.headers.toString(), isNot(contains(value)));
      }
      expect(request.method, 'GET');
      expect(request.body, isEmpty);
      expect(request.url.query, isEmpty);
      expect(request.headers['Authorization'], 'Bearer fixture');
      if (offline) throw const ApiFailure('network');
      return Response(
        jsonEncode({'owner': currentOwner, 'eligible': eligible}),
        200,
      );
    });
    addTearDown(local.close);
    repo = IdentityRepository(
      ApiClient(Transport(local)),
      const FlutterSecureStorage(),
    );
    connection = ChatConnection(repo, owner, createClient);
    addTearDown(connection.close);
  });
  final fails = throwsA(isA<ChatIssue>());
  test('默认本机，保存不调用模型。只发送当次问题或选中的一条回复', () async {
    expect(silicon.recommended, model);
    expect(await connection.load(), isNull);
    await configure();
    expect(checks, 1);
    expect(requests, isEmpty);
    final reopened = ChatConnection(repo, owner, createClient);
    addTearDown(reopened.close);
    expect((await reopened.load())?.enabled, isTrue);
    expect(await reopened.send(model, question), reply);
    final first = requests.single;
    expect(
      first.url.toString(),
      'https://api.siliconflow.cn/v1/chat/completions',
    );
    expect(first.method, 'POST');
    expect(first.followRedirects, isFalse);
    expect(first.headers['Authorization'], 'Bearer $fake');
    expect(body(first)['model'], model);
    expect(body(first)['messages'], [
      {'role': 'user', 'content': question},
    ]);
    for (final s in [owner, fake, 'fixture']) {
      expect(first.body, isNot(contains(s)));
    }
    await reopened.send(model, next, quote: reply);
    expect(
      body(requests.last)['messages'].single['content'],
      '引用之前的回复：\n$reply\n\n本次问题：\n$next',
    );
    await reopened.send(model, '另外写一句');
    expect(body(requests.last)['messages'].single['content'], '另外写一句');
  });
  test('测试连接只发固定样例，不保存或覆盖现有配置', () async {
    await configure(test: true);
    expect(await connection.load(), isNull);
    expect(body(requests.single)['messages'].single['content'], '请只回复“你好”。');
    await configure();
    await connection.configure(
      'Other/Chat',
      'sk-sample-another',
      adultConsent: true,
      test: true,
    );
    expect((await connection.load())?.model, model);
    await connection.send(model, question);
    expect(requests.last.headers['Authorization'], 'Bearer $fake');
  });
  test('不可切换到任意网址，同服务商可换模型，关闭后保留密钥，删除后不可复用', () async {
    await configure();
    await expectLater(
      connection.configure('https://example.org', '', adultConsent: true),
      fails,
    );
    await connection.configure('Other/Chat', '', adultConsent: true);
    await expectLater(connection.send(model, question), fails);
    await connection.send('Other/Chat', question);
    expect(requests.single.headers['Authorization'], 'Bearer $fake');
    await connection.disable();
    expect((await connection.load())?.enabled, isFalse);
    await expectLater(connection.send('Other/Chat', question), fails);
    await connection.erase();
    expect(await connection.load(), isNull);
    await expectLater(
      connection.configure(model, '', adultConsent: true),
      fails,
    );
    expect(requests, hasLength(1));
  });
  test('离线核权失败不覆盖原设置，不调用模型，可切回本机', () async {
    await configure();
    offline = true;
    await expectLater(
      connection.configure('Other/Chat', '', adultConsent: true),
      fails,
    );
    expect((await connection.load())?.model, model);
    await expectLater(connection.send(model, question), fails);
    await connection.disable();
    expect((await connection.load())?.enabled, isFalse);
    expect(requests, isEmpty);
  });
  test('拒绝未确认、关联儿童、身份不符和敏感粘贴内容', () async {
    await expectLater(
      connection.configure(model, fake, adultConsent: false, test: true),
      fails,
    );
    eligible = false;
    await expectLater(configure(test: true), fails);
    await expectLater(configure(), fails);
    eligible = true;
    await configure();
    for (final value in [
      fake,
      owner,
      '我的孩子叫小明',
      '密码是 abc',
      '地址 31.1234,120.1234',
    ]) {
      await expectLater(connection.send(model, value), fails);
      await expectLater(connection.send(model, question, quote: value), fails);
    }
    eligible = false;
    await expectLater(connection.send(model, question), fails);
    eligible = true;
    currentOwner = 'YY0000000002';
    await expectLater(connection.send(model, question), fails);
    await expectLater(
      ChatConnection(repo, currentOwner, createClient).load(),
      fails,
    );
    expect(requests, isEmpty);
  });
  test('异常不重试、不转发服务端原文或自动切换', () async {
    await configure();
    for (final code in [302, 400, 401, 402, 403, 404, 429, 500]) {
      status = code;
      await expectLater(
        connection.send(model, question),
        throwsA(
          isA<ChatIssue>().having(
            (e) => e.message,
            '提示',
            isNot(contains(fake)),
          ),
        ),
      );
    }
    expect(requests, hasLength(8));
    expect((await connection.load())?.enabled, isTrue);
  });
  test('取消和切换账号时丢弃迟到的结果', () async {
    await configure();
    for (var i = 0; i < 2; i++) {
      gate = Completer<void>();
      final response = connection.send(model, question);
      await Future<void>.delayed(Duration.zero);
      expect(requests, hasLength(i + 1));
      if (i == 0) {
        connection.cancel();
      } else {
        IdentityRepository.sessionRevision.value++;
      }
      gate!.complete();
      await expectLater(response, fails);
    }
    await expectLater(connection.send(model, question), fails);
    expect(requests, hasLength(2));
  });
  test('另一连接在核权时删除，阻止旧发送、测试和保存', () async {
    final other = ChatConnection(repo, owner, createClient);
    addTearDown(other.close);
    for (final action in <Future<Object> Function()>[
      () => connection.send(model, question),
      () => configure(test: true),
      () => configure(),
      () => connection.configure(model, '', adultConsent: true),
    ]) {
      await configure();
      final before = checks;
      authGate = Completer<void>();
      final rejected = expectLater(action(), fails);
      await Future<void>.delayed(Duration.zero);
      expect(checks, before + 1);
      await other.erase().timeout(const Duration(seconds: 2));
      authGate!.complete();
      await rejected;
      expect(await other.load(), isNull);
      expect(requests, isEmpty);
    }
  });
  test('注销在写入回调中清理，各服务分区不复活，保留另一账号', () async {
    await configure();
    final key = ChatVault.slot(owner, silicon);
    final other = ChatVault.slot('YY0000000002', silicon);
    final fixture = ChatVault.slot(owner, ChatProvider.fixture);
    await ChatVault.storage.write(key: other, value: 'other');
    await ChatVault.storage.write(key: fixture, value: 'fixture');
    Future<void>? cleared;
    void clear(String? value) {
      if (value != null) cleared ??= ChatVault.eraseFor(owner);
    }

    ChatVault.storage.registerListener(key: key, listener: clear);
    addTearDown(
      () => ChatVault.storage.unregisterListener(key: key, listener: clear),
    );
    await expectLater(
      connection.configure(model, 'sk-replaced-fixture', adultConsent: true),
      fails,
    );
    await cleared!;
    expect(await connection.load(), isNull);
    expect(await ChatVault.storage.read(key: fixture), isNull);
    expect(await ChatVault.storage.read(key: other), 'other');
  });
  test('另一连接清除或注销后拒收已发请求回包', () async {
    final other = ChatConnection(repo, owner, createClient);
    addTearDown(other.close);
    for (final clear in [other.erase, () => ChatVault.eraseFor(owner)]) {
      await configure();
      gate = Completer<void>();
      final rejected = expectLater(connection.send(model, question), fails);
      await Future<void>.delayed(Duration.zero);
      expect(requests, isNotEmpty);
      await clear();
      gate!.complete();
      await rejected;
      expect(await connection.load(), isNull);
      requests.clear();
    }
  });
  test('切换服务商即使目标已有配置也须重填和重新同意', () async {
    await configure();
    var active = connection;
    for (final target in [
      ChatProvider.fixture,
      silicon,
      ChatProvider.fixture,
    ]) {
      final old = active;
      active = ChatConnection.switched(old, target, createClient);
      addTearDown(active.close);
      await expectLater(old.send(model, question), fails);
      expect(await active.load(), isNull);
      await expectLater(active.send(model, question), fails);
      await expectLater(active.configure(model, '', adultConsent: true), fails);
      final key = 'sk-fixture-${target.name}-${requests.length}';
      await expectLater(
        active.configure(model, key, adultConsent: false),
        fails,
      );
      await active.configure(model, key, adultConsent: true);
      await active.send(model, question);
      expect(requests.last.url, target.endpoint);
      expect(requests.last.headers['Authorization'] == 'Bearer $key', isTrue);
      expect(utf8.decode(requests.last.bodyBytes).contains(key), isFalse);
    }
    expect(requests, hasLength(3));
  });
  testWidgets('旧设置换模型和编辑 ID 需重新确认，后台与换号清除草稿', (t) async {
    final old = await configure();
    await t.pumpWidget(
      MaterialApp(home: Scaffold(body: ChatSettings(connection, old))),
    );
    Future<void> tap(String text) async {
      final f = find.text(text);
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    bool agreed() => t.widget<Checkbox>(find.byType(Checkbox)).value!;
    expect(agreed(), isTrue);
    await tap('自定义对话模型 · 硅基流动');
    expect(agreed(), isFalse);
    await t.ensureVisible(find.byType(Checkbox));
    await t.tap(find.byType(Checkbox));
    await t.pumpAndSettle();
    expect(agreed(), isTrue);
    await t.enterText(find.byType(TextField), 'Other/Chat');
    await t.pump();
    expect(agreed(), isFalse);
    await tap('更换密钥');
    final field = find.byType(TextField).last;
    final controller = t.widget<TextField>(field).controller!;
    await t.enterText(field, fake);
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      t.binding.handleAppLifecycleStateChanged(state);
    }
    await t.pumpAndSettle();
    expect(controller.text, isEmpty);
    expect((await connection.load())?.model, model);
    await tap('更换密钥');
    await t.enterText(field, fake);
    IdentityRepository.sessionRevision.value++;
    await t.pumpAndSettle();
    expect(controller.text, isEmpty);
    expect(find.text('账号已切换，请返回。'), findsOneWidget);
    expect(requests, isEmpty);
  });
  testWidgets('从助手顶部设置，取消引用不调用，确认仅附选中回复，移除密钥回到本机', (t) async {
    t.view.physicalSize = const Size(430, 930);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          identityProvider.overrideWithValue(repo),
          chatClientFactory.overrideWithValue(createClient),
        ],
        child: const MaterialApp(home: Scaffold(body: AssistantButton())),
      ),
    );
    Future<void> tap(Finder f) async {
      await t.ensureVisible(f.last);
      await t.pumpAndSettle();
      await t.tap(f.last);
      await t.pumpAndSettle();
    }

    await tap(find.text('我的助手'));
    await tap(find.text('选择模型'));
    final keyField = find.byType(TextField).last;
    expect(t.widget<TextField>(keyField).obscureText, isTrue);
    await t.enterText(keyField, fake);
    await tap(find.byType(CloseButton));
    await tap(find.text('选择模型'));
    expect(t.widget<TextField>(keyField).controller!.text, isEmpty);
    expect(checks, 0);
    expect(requests, isEmpty);
    await t.enterText(keyField, fake);
    await tap(find.byType(Checkbox));
    await tap(find.text('测试连接'));
    expect(find.textContaining('连接成功'), findsOneWidget);
    expect(await connection.load(), isNull);
    await tap(find.text('保存并使用'));
    expect(find.text('DeepSeek-V4.1-Flash'), findsOneWidget);
    await t.enterText(find.byType(TextField), question);
    await tap(find.byTooltip('发送'));
    await tap(find.text('引用回复'));
    await t.enterText(find.byType(TextField), next);
    await tap(find.byTooltip('发送'));
    await tap(find.text('取消'));
    expect(requests, hasLength(2));
    await tap(find.byTooltip('发送'));
    await tap(find.text('确认发送'));
    expect(requests, hasLength(3));
    expect(body(requests.last)['messages'].single['content'], contains(reply));
    expect(
      body(requests.last)['messages'].single['content'],
      isNot(contains(question)),
    );
    await tap(find.text('DeepSeek-V4.1-Flash'));
    await tap(find.text('删除本机密钥'));
    await tap(find.text('确认删除'));
    expect(find.text('选择模型'), findsOneWidget);
    expect(await connection.load(), isNull);
  });
}

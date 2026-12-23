import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/backup_copy.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/features/restore_button.dart';

import 'accounts.dart';

class _DropReply extends Transport {
  bool lost = false;
  String? expected;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    final result = await super.send(method, path, body: body, token: token);
    if (body?['action'] == 'request') {
      expected = result['code'];
    }
    if (body?['action'] == 'consume' && result['ready'] == true && !lost) {
      lost = true;
      throw const ApiFailure('network');
    }
    return result;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('两端在线交接，回执丢失后原目标重试', (t) async {
    const phone = String.fromEnvironment('RESTORE_PHONE');
    expect(phone, hasLength(11));
    final source = Platform.isIOS;
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final transport = _DropReply();
    addTearDown(transport.close);
    final repo = IdentityRepository(ApiClient(transport), vault);
    final marker = 'restore-test-$phone';
    if (await vault.read(key: marker) != null) {
      final owner = (await repo.diaryOwner())!;
      await expectLater(
        repo.authenticated((a, t) => a.backupIndex(t)),
        throwsA(isA<ApiFailure>()),
      );
      expect((await diaryRows(owner)).single['body'], '虚构跨端');
      debugPrint('RESTORE_COLD_OFFLINE_OK');
      return;
    }
    final owner = (await testAccount(repo, phone, '虚构跨端')).profile.yangyangId;
    final code = base64Url.encode(
      sha256.convert(utf8.encode('synthetic-fixture-$phone')).bytes,
    );
    Future<DeviceBoard> devices() =>
        repo.authenticated((a, t) => a.deviceBoard(t));
    String? ticket;
    if (source) {
      await diaryRows(
        owner,
        append: {
          'author': owner,
          'body': '虚构跨端',
          'kind': '日记',
          'time': DateTime.now().toIso8601String(),
          'backup': true,
        },
      );
      final row = (await diaryRows(owner, checkpoint: true)).single
        ..remove('author')
        ..remove('backup')
        ..['version'] = 0;
      await createArchive(
        owner,
        '个人',
        code,
        utf8.encode(
          jsonEncode({
            'owner': owner,
            'scope': '个人',
            'items': [row],
          }),
        ),
        (r) => repo.authenticated((a, t) => a.backupBlock(r, t)),
        () async => true,
      );
      // Simulate reading the short-lived pairing code off the other screen.
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 18743);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        if (req.uri.path == '/$phone') {
          ticket = await utf8.decoder.bind(req).join();
        }
        await req.response.close();
      });
      debugPrint('RESTORE_SOURCE_READY');
      for (int i = 0; i < 240; i++) {
        final pending = (await devices()).pending;
        if (pending.isNotEmpty) {
          await repo.authenticated(
            (a, t) => a.approveDevice(
              DeviceApproval(
                password: testPassword,
                recover: false,
                code: pending.single.code,
              ),
              t,
            ),
          );
          break;
        }
        await t.pump(const Duration(seconds: 1));
      }
    } else {
      expect(await diaryRows(owner), isEmpty);
      for (int i = 0; i < 40 && !(await devices()).here.trusted; i++) {
        await t.pump(const Duration(milliseconds: 500));
      }
    }
    final info = (await repo.authenticated((a, t) => a.backupIndex(t)))
        .entries
        .single;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: RestoreButton(
              info: info,
              owner: owner,
              repo: repo,
              active: () => true,
            ),
          ),
        ),
      ),
    );
    Future<Finder> wait(String label) async {
      final f = find.textContaining(label);
      for (int i = 0; i < 200 && !t.any(f); i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(f, findsOneWidget, reason: label);
      return f;
    }

    Future<void> tap(String label) async {
      final f = await wait(label);
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pump();
    }

    Future<void> preview() async {
      await tap('校验恢复清单');
      await t.enterText(find.byType(TextField), code);
      await tap('生成恢复清单');
    }

    await preview();
    if (source) {
      await wait('授权该设备');
      for (int i = 0; i < 300 && ticket == null; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(ticket, hasLength(16));

      final pairing = find.byKey(const ValueKey('transfer-code'));
      await t.tap(pairing);
      await t.pumpAndSettle();
      await t.enterText(pairing, ticket!);
      await t.pumpAndSettle();
      expect(t.widget<TextField>(pairing).controller!.text == ticket, isTrue);
      await tap('授权该设备');
      await wait('已核对原件');
      debugPrint('RESTORE_SOURCE_CONFIRMED');
    } else {
      await tap('确认恢复并请求');
      final text = t.widget<Text>(await wait('请在原设备')).data!;
      final http = HttpClient();
      final request = await http.post('127.0.0.1', 18743, '/$phone');
      expect(
        transport.expected == RegExp('[a-f0-9]{16}').firstMatch(text)![0],
        isTrue,
      );
      request.write(RegExp('[a-f0-9]{16}').firstMatch(text)![0]);
      await (await request.close()).drain<void>();
      http.close();
      await wait('未写入');
      expect(transport.lost, isTrue);
      expect(await diaryRows(owner), isEmpty);
      await preview();
      await tap('确认恢复原件');
      await wait('恢复完成');
      expect((await diaryRows(owner)).single['body'], '虚构跨端');
      await vault.write(key: marker, value: 'cold');
      debugPrint('RESTORE_RETRY_OK');
    }
  }, timeout: const Timeout(Duration(minutes: 6)));
}

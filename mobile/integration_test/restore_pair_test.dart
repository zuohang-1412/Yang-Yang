import 'dart:async';

import 'package:uuid/uuid.dart';
import 'package:yangyang/features/diary.dart' show videoCover;
import 'package:yangyang/features/originals.dart';
import 'package:yangyang/features/archive_marks.dart';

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
import 'backup_sample.dart';

import 'dart:typed_data';

class _DropReply extends Transport {
  bool offline = false;
  bool lost = false;
  String? expected;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) throw const ApiFailure("network");
    final result = await super.send(method, path, body: body, token: token);
    if (body?['action'] == 'request') {
      expected = result['code'];
    }
    if (!const bool.fromEnvironment('ARCHIVE_DURING_RESTORE') &&
        body?['action'] == 'consume' &&
        result['ready'] == true &&
        !lost) {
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
    Future<void> verifyBytes(String owner) async {
      final output = BytesBuilder();
      await backupClip(owner, (await diaryRows(owner)).single, (bytes) async {
        output.add(bytes);
      });
      expect(
        base64Decode(ascii.decode(output.takeBytes())),
        orderedEquals(sampleVideo()),
      );
    }

    if (await vault.read(key: marker) != null) {
      final owner = (await repo.diaryOwner())!;
      await expectLater(
        repo.authenticated((a, t) => a.backupIndex(t)),
        throwsA(isA<ApiFailure>()),
      );
      await verifyBytes(owner);
      final marks = ArchiveMarks(owner);
      await marks.load();
      expect(marks.contains((await diaryRows(owner)).single['id']), isTrue);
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
    late String checklist;
    Future<void> checkMissing(int count) async {
      final inventory = await readVideos(owner, () => true);
      expect(
        missingVideos(owner, checklist, inventory.present),
        hasLength(count),
      );
    }

    if (source) {
      final raw = sampleVideo();
      int offset = 0;
      final messenger = t.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(clipChannel, (call) async {
        if (call.method != 'readVideo') return null;
        final end = (offset + 131072).clamp(0, raw.length);
        final bytes = raw.sublist(offset, end);
        offset = end;
        return bytes;
      });
      await diaryRows(
        owner,
        appendActive: () => true,
        append: {
          'author': owner,
          'body': '虚构跨端',
          'kind': '时光日记',
          '_clip': (Uri url) async {},
          'time': DateTime.now().toIso8601String(),
          'backup': true,
        },
      );
      messenger.setMockMethodCallHandler(clipChannel, null);
      final row = (await diaryRows(owner, checkpoint: true)).single
        ..remove('author')
        ..remove('backup')
        ..['version'] = 0
        ..['clip'] = base64Encode(raw);
      final ref = (await readVideos(owner, () => true)).present.single;
      final share = Completer<void>(),
          shared = Completer<void>(),
          backup = Completer<void>(),
          ready = Completer<void>();
      // Simulate reading the short-lived pairing code off the other screen.
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 18743);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        if (req.uri.path == '/$phone/list') {
          req.response.write(ref);
        } else if (req.uri.path == '/$phone/share') {
          share.complete();
          await shared.future;
          req.response.write(ref);
        } else if (req.uri.path == '/$phone/backup') {
          backup.complete();
          await ready.future;
          req.response.write(ref);
        } else if (req.uri.path == '/$phone') {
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
      await share.future.timeout(const Duration(seconds: 40));
      await _shareCover(repo, owner, phone, row['id'], transport);
      shared.complete();
      await backup.future.timeout(const Duration(seconds: 40));
      transport.offline = false;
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
      ready.complete();
    } else {
      expect(await diaryRows(owner), isEmpty);
      for (int i = 0; i < 40 && !(await devices()).here.trusted; i++) {
        await t.pump(const Duration(milliseconds: 500));
      }
      final client = HttpClient();
      Future<String> stage(String name) async {
        final req = await client.get('127.0.0.1', 18743, '/$phone/$name');
        return utf8.decoder.bind(await req.close()).join();
      }

      checklist = await stage('list');
      await checkMissing(1);
      expect(await stage('share'), checklist);
      await checkMissing(1);
      expect(
        (await repo.authenticated((a, t) => a.backupIndex(t))).entries,
        isEmpty,
      );
      expect(await stage('backup'), checklist);
      client.close();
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
      final original = (await diaryRows(owner)).single;
      await ArchiveMarks(owner).sync(repo, row: original['id']);

      final pairing = find.byKey(const ValueKey('transfer-code'));
      await t.ensureVisible(pairing);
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
      if (!const bool.fromEnvironment('ARCHIVE_DURING_RESTORE')) {
        await wait('未写入');
        expect(transport.lost, isTrue);
        expect(await diaryRows(owner), isEmpty);
        await preview();
        await tap('确认恢复原件');
      }
      await wait('恢复完成');
      await verifyBytes(owner);
      final marks = ArchiveMarks(owner);
      await marks.load();
      expect(marks.contains((await diaryRows(owner)).single['id']), isTrue);
      await checkMissing(0);
      expect((await diaryRows(owner)).single['body'], '虚构跨端');
      await vault.write(key: marker, value: 'cold');
      debugPrint('RESTORE_RETRY_OK');
    }
  }, timeout: const Timeout(Duration(minutes: 6)));
}

Future<void> _shareCover(
  IdentityRepository repo,
  String owner,
  String phone,
  String id,
  _DropReply source,
) async {
  final api = ApiClient(Transport());
  addTearDown(api.transport.close);
  final family = await testSession(api, '138${phone.substring(3)}', '虚构家人');
  final invitation = await api.invitePartner(
    PartnerRequest(
      yangyangId: owner,
      requestId: const Uuid().v4(),
      intent: 'new_family',
    ),
    family.token,
  );
  await repo.authenticated(
    (a, t) => a.acceptPartner(
      InvitationAction(invitationId: invitation.invitationId),
      t,
    ),
  );
  final home = await repo.authenticated(
    (a, t) async => (await a.localFamilies(t)).items.single,
  );
  final peer = (await api.localFamilies(family.token)).items.single;
  final scope = PhotoScope(family: peer.familyId, member: peer.member);
  final target = (await api.videoBoard(scope, family.token)).here;
  final asset = const Uuid().v4();
  late Uint8List cover;
  await readClip(owner, id, () => true, (url) async {
    cover = await videoCover(url);
  });
  final digest = sha256.convert(cover).toString();
  await repo.authenticated(
    (a, t) => uploadVideo(
      t,
      PhotoChange(
        family: home.familyId,
        member: home.member,
        target: target,
        recipient: peer.member,
        asset: asset,
        version: 0,
        access: 'preview',
        data: '',
        digest: digest,
      ).toJson(),
      null,
      cover: cover,
    ),
  );
  source.offline = true;
  final receipt = (await api.videoBoard(scope, family.token)).items.single;
  expect(receipt.digest, digest);
  expect(receipt.size, cover.length);
  expect(receipt.access, 'preview');
  Future<PhotoFile> read(String kind) => api.readVideoFile(
    VideoRead(
      family: peer.familyId,
      member: peer.member,
      asset: asset,
      version: 1,
      kind: kind,
      part: 0,
    ),
    family.token,
  );
  expect((await read('preview')).data, isNotEmpty);
  await expectLater(read('original'), throwsA(isA<ApiFailure>()));
}

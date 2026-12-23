import 'package:yangyang/features/originals.dart';
import 'package:yangyang/features/reminders.dart'
    show DailyRunner, dailyChannel;
import 'package:yangyang/main.dart' as app;
import 'package:sqlite3/sqlite3.dart' show sqlite3;

import 'dart:io';

import 'package:flutter/services.dart' show MethodChannel;

import 'dart:convert';

import 'package:uuid/uuid.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'accounts.dart';
import 'backup_sample.dart';

import 'package:yangyang/features/backup_manifest.dart';

import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/backup_copy.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Offline extends Transport {
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async => throw const ApiFailure('network');
}

@pragma('vm:entry-point')
Future<void> dailyMain() => app.dailyMain();

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // A standalone iOS launch can attach the system semantics owner after main.
  // Let the platform settle before the test binding records its baseline.
  if (Platform.isIOS &&
      const String.fromEnvironment('RESTORE_COLD_RUN').isNotEmpty) {
    setUpAll(() => Future<void>.delayed(const Duration(seconds: 2)));
  }
  testWidgets('个人密钥确认和本机读回', (t) async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    c.listen(identityProvider, (_, _) {});
    final repo = c.read(identityProvider);
    const cold = String.fromEnvironment('RESTORE_COLD_RUN');
    const secure = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    const daily = String.fromEnvironment('DAILY_RUN');
    if (daily.isNotEmpty && await secure.read(key: daily) != null) {
      final current = (await repo.diaryOwner())!;
      expect(await diaryRows(current), isNotEmpty);
      expect(await DailyRunner.check(force: true), false);
      debugPrint(
        'DAILY_COLD_PENDING ${await dailyChannel.invokeMethod<bool>("pending")}',
      );
      debugPrint('DAILY_OFFLINE_OK');
      return;
    }
    if (cold.isNotEmpty &&
        await secure.read(key: 'restore-run-$cold') != null) {
      final current = (await repo.diaryOwner())!;
      await expectLater(
        repo.authenticated((a, t) => a.backupIndex(t)),
        throwsA(isA<ApiFailure>()),
      );
      final restored = await diaryRows(current);
      expect(restored, hasLength(2));
      final output = BytesBuilder();
      await backupClip(
        current,
        restored.singleWhere((r) => r['video'] != null),
        (bytes) async {
          output.add(bytes);
        },
      );
      expect(
        base64Decode(ascii.decode(output.takeBytes())),
        orderedEquals(sampleVideo()),
      );
      expect(restored.singleWhere((r) => r['photo'] != null)['body'], '虚构日记');
      debugPrint('RESTORE_OFFLINE_OK');
      return;
    }
    final phone =
        '139${DateTime.now().microsecondsSinceEpoch.toString().substring(8)}';
    final owner = (await testAccount(repo, phone, '虚构')).profile.yangyangId;
    final peerApi = ApiClient(Transport());
    addTearDown(peerApi.transport.close);
    final peer = await testSession(peerApi, '138${phone.substring(3)}', '虚构家人');
    final invite = await peerApi.invitePartner(
      PartnerRequest(
        yangyangId: owner,
        requestId: const Uuid().v4(),
        intent: 'new_family',
      ),
      peer.token,
    );
    await repo.authenticated(
      (a, t) => a.acceptPartner(
        InvitationAction(invitationId: invite.invitationId),
        t,
      ),
    );
    Future<LifeScope> enable(ApiClient a, String t) async {
      final scope = (await a.lifeBoard(t)).scopes.single;
      return a.changeLifeScope(
        LifeScope.fromJson({...scope.toJson(), 'enabled': true}),
        t,
      );
    }

    final family = await repo.authenticated(enable);
    await enable(peerApi, peer.token);
    LifeRequest story(String from, String to, String body) => LifeRequest(
      author: from,
      family: family.family,
      rosterVersion: family.revision,
      record: const Uuid().v4(),
      version: 0,
      readers: [LifeReader(publicId: to)],
      content: body,
    );
    await repo.authenticated(
      (a, t) => a.syncLife(story(owner, peer.profile.yangyangId, '虚构家庭文字'), t),
    );
    await peerApi.syncLife(
      story(peer.profile.yangyangId, owner, '排除来件'),
      peer.token,
    );
    const png =
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';
    final sample = {
      'author': owner,
      'kind': '时光日记',
      'subject': '自己',
      'body': '虚构日记',
      'backup': true,
      'time': DateTime.now().toIso8601String(),
    };
    await diaryRows(
      owner,
      appendActive: () => true,
      append: {
        ...sample,
        'photo': png,
        // Legacy original without a stored digest.
        'memory': '排除记忆',
        'apiKey': '排除凭据',
      },
    );
    await diaryRows(
      owner,
      appendActive: () => true,
      append: {...sample, 'draft': true, 'body': '排除草稿'},
    );
    final raw = sampleVideo();
    int offset = 0;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(clipChannel, (
      call,
    ) async {
      if (call.method != 'readVideo') return null;
      final end = (offset + 131072).clamp(0, raw.length);
      final chunk = raw.sublist(offset, end);
      offset = end;
      return chunk;
    });
    await diaryRows(
      owner,
      appendActive: () => true,
      append: {...sample, '_clip': (Uri url) async {}},
    );
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      clipChannel,
      null,
    );
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    Future<void> hit(Finder f) async {
      for (int i = 0; i < 80 && !t.any(f); i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(f, findsWidgets);
      await Scrollable.ensureVisible(t.element(f.last), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(f.last);
      await t.pumpAndSettle();
    }

    await hit(find.byTooltip('提醒与免打扰'));
    await hit(find.byTooltip('免费额度'));
    final localVideo = (await diaryRows(owner))
        .singleWhere((r) => r['video'] != null);
    final savedCode = videoCode(owner, localVideo);
    await hit(find.text('换机核对视频原件'));
    await hit(find.text('核对本机原件 / 重试'));
    await t.pump(const Duration(seconds: 1));
    expect(
      find.byWidgetPredicate(
        (w) => w is SelectableText && (w.data ?? '').contains(savedCode),
      ),
      findsOneWidget,
    );
    await hit(find.text('换机核对视频原件'));
    await hit(find.text('核对同步和备份内容'));
    await hit(find.text('个人备份 · 私人日记'));
    if (daily.isNotEmpty) {
      await hit(find.text('照片存到云'));
      await hit(find.text('开启个人自动备份'));
      final key = t
          .widget<Text>(find.byKey(const ValueKey('daily-code')))
          .data!;
      await hit(find.text('已抄录自动备份密钥'));
      for (final value in ['wrong', key]) {
        await t.enterText(find.byType(TextField), value);
        await hit(find.text('确认开启每日检查'));
        if (value == 'wrong') expect(find.text('密钥不一致'), findsOneWidget);
      }
      Future<List<BackupInfo>> index() async =>
          (await repo.authenticated((a, t) => a.backupIndex(t))).entries;
      Future<void> waitFor(int count) async {
        for (int i = 0; i < 100 && (await index()).length < count; i++) {
          await t.pump(const Duration(milliseconds: 150));
        }
        expect(await index(), hasLength(count));
        await t.pump(const Duration(seconds: 1));
      }

      debugPrint(
        'DAILY_NETWORK ${await dailyChannel.invokeMethod<String>("network")}',
      );
      debugPrint(
        'DAILY_SCHEDULER_ERROR ${t.any(find.textContaining("未能完成设置"))}',
      );
      await waitFor(1);
      final first = (await index()).single;
      final bytes = BytesBuilder();
      await verifyArchive(
        first,
        owner,
        key,
        (r) => repo.authenticated((a, t) => a.backupBlock(r, t)),
        inspect: bytes.add,
      );
      final items = jsonDecode(utf8.decode(bytes.takeBytes()))['items'] as List;
      expect(items.single['photo'] == png, true);
      expect(first.verifiedAt, 0);
      await hit(find.text('照片存到仅本机'));
      await hit(find.text('视频存到云'));
      // Inject transport changes only. Keep the real vault, diary, API and receipts.
      final binding = await secure.read(key: IdentityRepository.bindingKey);
      final settingsKey = 'daily.${sha256.convert(utf8.encode(binding!))}';
      final jobs = jsonDecode((await secure.read(key: settingsKey))!);
      final personal = jobs['个人'];
      final stateKey = personal['id'] as String;
      final before = jsonDecode((await secure.read(key: stateKey))!);
      var checks = 0;
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(dailyChannel, (
        call,
      ) async {
        if (call.method != 'network') return true;
        // During the first upload turn on Wi-Fi only, then lose Wi-Fi.
        if (++checks == 6) {
          personal['wifi'] = true;
          await secure.write(key: settingsKey, value: jsonEncode(jobs));
        }
        return checks > 6 ? 'other' : 'wifi';
      });
      try {
        expect(await DailyRunner.check(force: true), false);
        final paused = jsonDecode((await secure.read(key: stateKey))!);
        expect(paused['reason'], '等待 Wi-Fi');
        expect(paused['success'], before['success']);
        expect(await index(), hasLength(1));
      } finally {
        t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          dailyChannel,
          null,
        );
      }
      debugPrint('DAILY_WIFI_PAUSED');
      if (Platform.isIOS) {
        expect(await dailyChannel.invokeMethod<bool>('simulateDaily'), true);
        expect(await index(), hasLength(2));
        debugPrint('DAILY_IOS_INJECTED_ENGINE_OK');
      }
      final run = DailyRunner.check(force: true);
      expect(identical(run, DailyRunner.check()), true);
      expect(await run, true);
      await waitFor(2);
      final video = (await index()).singleWhere(
        (e) => e.archive != first.archive,
      );
      await verifyArchive(
        video,
        owner,
        key,
        (r) => repo.authenticated((a, t) => a.backupBlock(r, t)),
        inspect: bytes.add,
      );
      expect(
        (jsonDecode(utf8.decode(bytes.takeBytes()))['items'] as List)
                .single['clip'] ==
            base64Encode(raw),
        true,
      );
      await hit(find.byKey(ValueKey('backup-${family.family}')));
      await hit(find.textContaining('开启家庭自动备份'));
      await waitFor(3);
      expect(await DailyRunner.check(force: true), true);
      expect(await index(), hasLength(3));
      final saved = jsonDecode((await secure.read(key: settingsKey))!);
      expect(saved[family.family].containsKey('code'), false);
      final current = (await repo.authenticated((a, t) => a.lifeBoard(t)))
          .scopes
          .single;
      await repo.authenticated(
        (a, t) => a.changeLifeScope(
          LifeScope.fromJson({...current.toJson(), 'enabled': false}),
          t,
        ),
      );
      expect(await DailyRunner.check(force: true), false);
      expect((await index()).where((e) => e.scope == family.family), isEmpty);
      await hit(find.text('取消${family.family}自动备份'));
      expect(await DailyRunner.check(force: true), true);
      expect(await index(), hasLength(2));
      debugPrint(
        'DAILY_PENDING ${await dailyChannel.invokeMethod<bool>("pending")}',
      );
      // Switch only the isolated test device's session slot to a second
      // authenticated account. No task or recovery key may follow it.
      final token = await secure.read(key: IdentityRepository.sessionKey);
      try {
        await secure.write(
          key: IdentityRepository.sessionKey,
          value: peer.token,
        );
        await secure.write(
          key: IdentityRepository.bindingKey,
          value:
              '${sha256.convert(utf8.encode(peer.token))}:${peer.profile.yangyangId}',
        );
        expect(await repo.diaryOwner(), peer.profile.yangyangId);
        expect(await DailyRunner.check(force: true), true);
        expect(await index(), isEmpty);
      } finally {
        await secure.write(key: IdentityRepository.sessionKey, value: token);
        await secure.write(key: IdentityRepository.bindingKey, value: binding);
      }
      final changed = await diaryRows(
        owner,
        appendActive: () => true,
        append: {...sample, 'body': '检查前已删除'},
      );
      final removed = changed.singleWhere((r) => r['body'] == '检查前已删除');
      await diaryRows(
        owner,
        trash: true,
        edit: (
          id: removed['id'] as String,
          version: (removed['version'] ?? 0) as int,
          text: '',
          active: () => true,
        ),
      );
      expect(await DailyRunner.check(force: true), true);
      expect(await index(), hasLength(2));
      final last = await secure.read(key: stateKey);
      expect(await DailyRunner.check(), true);
      expect(await secure.read(key: stateKey), last);
      debugPrint('DAILY_ACCOUNT_DELETE_OK');
      await secure.write(key: daily, value: '1');
      debugPrint('DAILY_ENTRY_OK');
      return;
    }
    Future<String> submit() async {
      await hit(find.text('创建秧秧备份'));
      for (
        int i = 0;
        i < 80 && !t.any(find.byKey(const ValueKey("recovery-code")));
        i++
      ) {
        await t.pump(const Duration(milliseconds: 100));
      }
      final code = t
          .widget<Text>(find.byKey(const ValueKey('recovery-code')))
          .data!;
      await hit(find.textContaining('已抄录'));
      await t.pumpAndSettle();
      for (final value in ['wrong', code]) {
        await Scrollable.ensureVisible(
          t.element(find.byType(TextField)),
          alignment: 0.5,
        );
        await t.pumpAndSettle();
        await t.enterText(find.byType(TextField), value);
        await t.pump();
        await hit(find.text("确认并传输"));
        await t.pumpAndSettle();
        if (value != code) expect(find.text('密钥不一致'), findsOneWidget);
      }
      return code;
    }

    await hit(find.text("创建秧秧备份"));
    for (int i = 0; i < 60 && !t.any(find.textContaining('缺件 2')); i++) {
      await t.pump(const Duration(milliseconds: 150));
    }
    expect(find.textContaining('缺件 2'), findsOneWidget);
    expect(
      (await repo.authenticated((a, t) => a.backupIndex(t))).entries,
      isEmpty,
    );
    await hit(find.text('照片存到云'));
    await hit(find.text('视频存到云'));
    final code = await submit();
    for (
      int i = 0;
      i < 60 && find.textContaining('缺件 0').evaluate().isEmpty;
      i++
    ) {
      await t.pump(const Duration(milliseconds: 200));
    }
    expect(
      find.textContaining('缺件 0'),
      findsOneWidget,
      reason: t
          .widgetList<Text>(find.byType(Text))
          .map((v) => v.data)
          .where(
            (s) =>
                s != null &&
                (s.contains('备份') || s.contains('核对') || s.contains('一致')),
          )
          .join(','),
    );
    String reference(String scope) =>
        t.widget<Text>(find.byKey(ValueKey('source-manifest-$scope'))).data!;
    final personalReference = reference('个人');
    final reader = ApiClient(Transport());
    final token = (await testSession(reader, phone, '虚构')).token;
    final here = (await reader.deviceBoard(token)).here;
    expect(here.trusted, isFalse);
    await expectLater(reader.backupIndex(token), throwsA(isA<ApiFailure>()));
    await repo.authenticated(
      (a, t) => a.approveDevice(
        DeviceApproval(password: testPassword, recover: false, code: here.code),
        t,
      ),
    );
    final info = (await reader.backupIndex(token)).entries.single;
    expect(info.total, greaterThan(1));
    expect(info.verifiedAt, 0);
    final bytes = BytesBuilder();
    final actual = await verifyArchive(
      info,
      owner,
      code,
      (req) => reader.backupBlock(req, token),
      inspect: bytes.add,
    );
    final clear = bytes.takeBytes();
    expect(actual, sha256.convert(clear));
    final text = utf8.decode(clear);
    for (final secret in ['排除', code, token, testPassword]) {
      expect(text.contains(secret), isFalse);
    }
    final items = jsonDecode(text)['items'] as List;
    expect(items.length, 2);
    expect(items.every((r) => r['body'] == '虚构日记'), isTrue);
    expect(
      items.singleWhere((r) => r['photo'] != null)['photo'] == png,
      isTrue,
    );
    expect(
      items.singleWhere((r) => r['photo'] != null)['photoHash'],
      sha256.convert(utf8.encode(png)).toString(),
    );
    final rebuilt = SourceManifest();
    for (final item in items) {
      rebuilt.personal(item);
    }
    expect(
      rebuilt.code(info.archive, owner, '个人') == personalReference,
      isTrue,
    );
    expect(text.contains(personalReference), isFalse);
    final video = items.singleWhere((r) => r['clip'] != null);
    expect(videoCode(owner, video), savedCode);
    expect(video['clip'] == base64Encode(raw), isTrue);
    expect(video['video'], sha256.convert(raw).toString());

    expect(text.contains('虚构家庭文字'), isFalse);
    await hit(find.byKey(ValueKey('backup-${family.family}')));
    await hit(find.text('创建秧秧备份').last);
    for (int i = 0; i < 60 && !t.any(find.textContaining('缺件 0')); i++) {
      await t.pump(const Duration(milliseconds: 150));
    }
    expect(find.textContaining('缺件 0'), findsOneWidget);

    final index = await repo.authenticated((a, t) => a.backupIndex(t));
    expect(index.entries.length, 2);
    final shared = index.entries.singleWhere((e) => e.scope == family.family);
    final familyBytes = BytesBuilder();
    await repo.authenticated(
      (a, t) => verifyArchive(
        shared,
        owner,
        '',
        (r) => a.backupBlock(r, t),
        inspect: familyBytes.add,
      ),
    );
    final doc = jsonDecode(utf8.decode(familyBytes.takeBytes()));
    expect(doc['items'].single['body'], '虚构家庭文字');
    final entry = doc['items'].single;
    final familyInventory = SourceManifest()
      ..family(entry['id'], entry['body'], entry['version']);
    expect(
      familyInventory.code(shared.archive, owner, family.family) ==
          reference(family.family),
      isTrue,
    );
    expect(t.any(find.byKey(const ValueKey('source-manifest-个人'))), isFalse);
    expect((await peerApi.backupIndex(peer.token)).entries, isEmpty);
    await hit(find.byKey(ValueKey('backup-${family.family}')));
    await hit(find.text('校验恢复清单 · ${family.family}'));
    await hit(find.text('生成恢复清单'));
    for (int i = 0; i < 80 && !t.any(find.text('确认恢复家庭引用')); i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.textContaining('获准引用 1'), findsOneWidget);
    await repo.authenticated(
      (a, t) => a.stopLife(StopLife(author: owner, record: entry['id']), t),
    );
    await hit(find.text('确认恢复家庭引用'));
    for (int i = 0; i < 60 && !t.any(find.textContaining('未写入')); i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.textContaining('未写入'), findsOneWidget);
    expect(find.textContaining('获准引用 1'), findsNothing);
    // Only detach this test's newly registered synthetic account database.
    final dir = await const MethodChannel('yangyang/epoch')
        .invokeMethod<String>('diaryDirectory');
    final file = File(
      '$dir/diary-development-${sha256.convert(utf8.encode(owner))}.db',
    );
    final moved = await file.rename('${file.path}.fixture');
    addTearDown(() async {
      if (await moved.exists()) await moved.delete();
    });
    await hit(find.text('换机核对视频原件'));
    await t.enterText(
      find.descendant(
        of: find.byType(OriginalList),
        matching: find.byType(TextField),
      ),
      savedCode,
    );
    await hit(find.text('核对本机原件 / 重试'));
    await t.pump(const Duration(seconds: 1));
    expect(
      find.byWidgetPredicate(
        (w) => w is SelectableText && (w.data ?? '').contains('视频原件缺失'),
      ),
      findsOneWidget,
    );
    await hit(find.text('换机核对视频原件'));
    final originals = items.cast<Map<String, dynamic>>();
    Future<bool> yes() async => true;
    final legacy = await restorePersonal(owner, [
      {...originals.first}..remove('version'),
    ], verify: yes);
    expect(legacy.stale.single, contains('旧包'));
    final broken = await restorePersonal(owner, [
      {...video, 'clip': ''},
    ], verify: yes);
    expect(broken.missing, hasLength(1));
    final preview = await restorePersonal(owner, originals, verify: yes);
    expect(preview.originals, hasLength(2));
    var checks = 0;
    await expectLater(
      restorePersonal(
        owner,
        originals,
        approved: preview,
        verify: () async => ++checks == 1,
      ),
      throwsStateError,
    );
    expect(await diaryRows(owner), isEmpty);
    Future<void> previewUi() async {
      await hit(find.text('校验恢复清单 · 个人'));
      await t.enterText(find.byType(TextField).last, code);
      await hit(find.text('生成恢复清单'));
      for (int i = 0; i < 100 && !t.any(find.text('确认恢复原件')); i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('确认恢复原件'), findsOneWidget);
    }

    await previewUi();
    await hit(find.text('取消恢复'));
    expect(await diaryRows(owner), isEmpty);
    await previewUi();
    await hit(find.text('确认恢复原件'));
    for (int i = 0; i < 100 && !t.any(find.textContaining('恢复完成')); i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.textContaining('恢复完成'), findsOneWidget);
    final repeated = await restorePersonal(owner, originals, verify: yes);
    expect(repeated.originals.where((s) => s.contains('跳过')), hasLength(2));
    await restorePersonal(owner, originals, approved: repeated, verify: yes);
    final restored = await diaryRows(owner);
    expect(restored, hasLength(2));
    expect(
      restored.every((r) => r['backup'] == false && !r.containsKey('apiKey')),
      isTrue,
    );
    final recovered = BytesBuilder();
    await backupClip(owner, video, (data) async {
      recovered.add(data);
    });
    expect(
      base64Decode(ascii.decode(recovered.takeBytes())),
      orderedEquals(raw),
    );
    if (cold.isNotEmpty) {
      await secure.write(key: 'restore-run-$cold', value: 'ready');
      debugPrint('RESTORE_COLD_READY');
      return;
    }
    debugPrint('RESTORE_TRANSACTION_OK');
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpAndSettle();
    final offline = IdentityRepository(
      ApiClient(_Offline()),
      const FlutterSecureStorage(
        iOptions: IOSOptions(
          accessibility: KeychainAccessibility.unlocked_this_device,
        ),
      ),
    );
    final restarted = ProviderContainer(
      overrides: [identityProvider.overrideWithValue(offline)],
    );
    addTearDown(restarted.dispose);
    expect(await offline.diaryOwner(), owner);
    expect(
      (await diaryRows(owner)).where((e) => e['body'] == '虚构日记').length,
      2,
    );
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: restarted,
        child: const YangYangApp(),
      ),
    );
    await hit(find.byTooltip('提醒与免打扰'));
    await hit(find.byTooltip('免费额度'));
    await hit(find.text('核对同步和备份内容'));
    for (int i = 0; i < 60 && !t.any(find.textContaining('范围待核对')); i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.textContaining('范围待核对'), findsOneWidget);
    expect(find.text('创建秧秧备份'), findsNothing);
    final id = video['id'] as String;
    final dbName = 'diary-development-${sha256.convert(utf8.encode(owner))}';
    final secret = (await secure.read(key: dbName))!;
    expect(
      utf8
          .decode(await file.readAsBytes(), allowMalformed: true)
          .contains('虚构日记'),
      isFalse,
    );
    void damage(String statement, List<Object?> args) {
      final db = sqlite3.open(file.path);
      try {
        db.execute("PRAGMA key = '$secret'");
        db.execute(statement, args);
      } finally {
        db.close();
      }
    }

    damage('DELETE FROM journal_clip WHERE story=? AND part=0', [id]);
    final damaged = await restorePersonal(owner, originals, verify: yes);
    expect(damaged.missing.single, contains('缺块'));

    await diaryRows(
      owner,
      edit: (id: id, version: 0, text: '修改', active: () => true),
    );
    final conflict = await restorePersonal(owner, originals, verify: yes);
    expect(conflict.stale.single, contains('冲突'));
    await diaryRows(
      owner,
      edit: (id: id, version: 1, text: '', active: () => true),
      trash: true,
    );
    await eraseTrash(owner, id, 'permanent', yes, diaryVersion: 2);
    await expectLater(
      restorePersonal(owner, originals, approved: preview, verify: yes),
      throwsStateError,
    );
    final erased = await restorePersonal(owner, originals, verify: yes);
    expect(erased.stale.single, contains('删除'));
    expect(await diaryRows(owner), hasLength(1));
    final photo = originals.singleWhere((r) => r['photo'] != null);
    await diaryRows(
      owner,
      edit: (
        id: photo['id'] as String,
        version: 0,
        text: '',
        active: () => true,
      ),
      trash: true,
      trashDays: 7,
    );
    damage(
      r"UPDATE diary SET payload=json_set(payload,'$.expiresAt',?) WHERE id=?",
      ['2000-01-01T00:00:00Z', photo['id']],
    );
    final expired = await restorePersonal(owner, originals, verify: yes);
    expect(expired.stale, hasLength(2));
    expect(await diaryRows(owner, includeTrash: true), isEmpty);
    reader.transport.close();
  });
}

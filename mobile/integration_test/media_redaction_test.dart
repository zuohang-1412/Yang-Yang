import 'package:yangyang/features/diary.dart';
import 'package:yangyang/features/diary_store.dart' show clipChannel;

import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

import 'package:crypto/crypto.dart';

import 'dart:convert';

import 'package:yangyang/features/media_redaction.dart';
import 'package:yangyang/api/client.g.dart' hide Archive;
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:yangyang/features/identity/data/identity_repository.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('逐帧遮挡、另存及撤权', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = Transport();
    addTearDown(link.close);
    final c = ProviderContainer(
      overrides: [
        identityProvider.overrideWithValue(
          IdentityRepository(ApiClient(link), vault),
        ),
      ],
    );
    addTearDown(c.dispose);
    final repo = c.read(identityProvider);
    Future<void> tap(Finder f, String label) async {
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
      await t.pump(const Duration(milliseconds: 400));

      for (var i = 0; i < 60 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(f, findsWidgets, reason: label);
      await Scrollable.ensureVisible(t.element(f.last), alignment: 0.5);
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
      await t.tap(f.last);
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
    }

    Future<void> hit(String label) => tap(find.text(label), label);
    const native = bool.fromEnvironment('NATIVE_GIF');
    Future<void> see(String text) async {
      for (
        var i = 0;
        i < 200 && find.textContaining(text).evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.textContaining(text), findsWidgets, reason: text);
    }

    const restore = bool.fromEnvironment('READ_BACK');
    const phone = String.fromEnvironment('PHONE');
    expect(Uri.parse(Transport.origin).host, '127.0.0.1');
    expect(const bool.fromEnvironment('ISOLATED_HEALTH_SIMULATOR'), isTrue);
    final data = await link.send('GET', '/fixture/${phone.substring(7)}');
    final pass = data['password'] as String;
    if (restore) {
      expect(await repo.restore(), isNotNull);
    } else {
      await repo.login(phone, pass);
      final board = await repo.authenticated((api, t) => api.deviceBoard(t));
      if (!board.here.trusted) {
        expect(board.canRecover, isTrue);
        final trusted = await repo.authenticated(
          (api, t) => api.approveDevice(
            DeviceApproval(
              password: pass,
              recover: true,
              code: board.here.code,
            ),
            t,
          ),
        );
        expect(trusted.trusted, isTrue);
      }
    }

    final home = (await repo.authenticated((a, t) => a.localFamilies(t)))
        .items
        .single;
    final rows = (data['rows'] as List).cast<Map<String, dynamic>>().toList();
    final owner = rows.first['author'] as String;
    final original = sha256
        .convert(base64Decode(rows.first['photo']))
        .toString();
    final n = phone.substring(7);
    if (!restore) {
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: const MaterialApp(home: Scaffold(body: Diary())),
        ),
      );
      await t.pumpAndSettle();
      await tap(find.byType(DropdownButton<String>), '类型');
      await hit('照片或视频');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      if (!native) {
        messenger.setMockMethodCallHandler(clipChannel, (call) async {
          if (call.method == 'pickJournalMedia') {
            return [base64Decode(data['gif'])];
          }
          return null;
        });
      }
      try {
        await tap(find.byKey(const ValueKey('add-media')), '加入动图');
        debugPrint('SELECT GIF');
        for (
          int k = 0;
          k < 1000 && find.byTooltip('移除第1项').evaluate().isEmpty;
          k++
        ) {
          await t.pump(const Duration(milliseconds: 100));
        }
        expect(find.byTooltip('移除第1项'), findsOneWidget);
      } finally {
        messenger.setMockMethodCallHandler(clipChannel, null);
      }
      await hit('保存');
      await t.pump(const Duration(seconds: 2));
      await t.pumpAndSettle();
    }
    final records = await repo.authenticated((a, t) => a.privateRecordIndex(t));
    final gif = records.items.singleWhere(
      (e) => e.kind == 'diary' && !rows.any((r) => r['id'] == e.record),
    );
    final stored = await repo.authenticated(
      (a, t) =>
          a.readPrivateRecord(RecordKey(kind: 'diary', record: gif.record), t),
    );
    final g = jsonDecode(stored.payload) as Map<String, dynamic>;
    expect(g['photo'] == data['gif'], isTrue);
    rows.add({...g, 'id': gif.record});
    for (final (i, ext) in ['png', 'mp4', 'gif'].indexed) {
      bool cancel = true;
      final dir = await (await getTemporaryDirectory()).createTemp('mask-');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/Copy.$ext');
      await t.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          home: MediaRedaction(
            owner: owner,
            repo: repo,
            home: home,
            rows: [rows[i]],
            destination: (method, args) async {
              switch (method) {
                case 'pickStories':
                  return !cancel;
                case 'writeStory':
                  final payload = args as Map;
                  if (payload["name"] != "Copy.$ext") {
                    throw StateError("name");
                  }
                  await file.writeAsBytes(
                    payload['bytes'] as Uint8List,
                    flush: true,
                  );
                case 'finishStories':
                  if (args != true && await file.exists()) await file.delete();
                default:
                  throw StateError(method);
              }
              return null;
            },
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), '虚构接收人');
      await hit('核对转交权限');
      if (i == 0 && !restore) {
        await see('允许转交');
        await tap(find.textContaining('允许转交'), '同意一人');
        await see('撤回转交');
        expect(find.text('查看原片'), findsNothing);
        await tap(find.textContaining('允许转交'), '同意另一人');
      }
      await see('查看原片');
      await hit('查看原片');
      await see('依次点选');
      if (i == 0) {
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        await t.pump();
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await see('已中断');
        expect(find.byType(Image), findsNothing);
        await hit('核对转交权限');
        await see('查看原片');
        await hit('查看原片');
        await see('依次点选');
      }
      final canvas = find.byKey(const Key('mask-canvas'));
      await Scrollable.ensureVisible(t.element(canvas), alignment: 0.5);
      await t.pumpAndSettle();
      final rect = t.getRect(canvas);
      expect(rect.width / rect.height, closeTo(160 / 96, 0.01));
      await t.tapAt(rect.topLeft + const Offset(1, 1));
      await t.pump();
      await t.tapAt(rect.centerRight - const Offset(1, 0));
      await see('已选 1/16');
      await hit('生成遮挡预览');
      await see('成品预览');
      if (i > 0) {
        expect(
          t.widget<CheckboxListTile>(find.byType(CheckboxListTile)).onChanged,
          isNull,
        );
        await hit('末帧');
        await see('第 12 / 12 帧');
        await hit('首帧');
        await see('第 1 / 12 帧');
      }
      if (i == 2 && !restore) {
        await hit('返回调整');
        await see('依次点选');
        await hit('生成遮挡预览');
        await see('成品预览');
        expect(
          t.widget<CheckboxListTile>(find.byType(CheckboxListTile)).onChanged,
          isNull,
        );
        await hit('末帧');
        await see('第 12 / 12 帧');
      }
      await tap(find.byType(Checkbox), '核对');
      await hit('另存无声副本');
      await see('已取消，未另存');
      expect(await file.exists(), isFalse);
      cancel = false;
      await hit('另存无声副本');
      await see('已另存 Copy.$ext');
      await link.send(
        'POST',
        '/output/$n/$ext',
        body: {'data': base64Encode(await file.readAsBytes())},
      );
      if (restore && i == 0) {
        CardFrame request([String stamp = '', String key = '']) => CardFrame(
          family: home.familyId,
          member: home.member,
          record: rows.first['id'],
          mode: 'mask',
          digest: original,
          recipient: sha256.convert(utf8.encode('虚构接收人')).toString(),
          subject: key,
          revision: stamp,
        );
        final state = await repo.authenticated(
          (a, t) => a.cardFrame(request(), t),
        );
        await repo.authenticated(
          (a, t) =>
              a.cardFrame(request(state.revision, state.subjects.first.key), t),
        );
        await see('已中断');
        expect(find.byType(Image), findsNothing);
      } else if (restore && i == 2) {
        await repo.signOut();
        await repo.login(data['other']['phone'], data['other']['password']);
        await t.pump();
        expect(find.byType(Image), findsNothing);
        await repo.signOut();
      } else {
        await hit('取消处理');
        expect(find.byType(Image), findsNothing);
      }
    }
  });
}

import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

import 'package:crypto/crypto.dart';

import 'dart:convert';

import 'package:yangyang/features/photo_copies.dart';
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
  testWidgets('成长年册与冷启', (t) async {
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
        const Duration(seconds: 60),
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
        const Duration(seconds: 60),
      );
      await t.tap(f.last);
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 60),
      );
    }

    Future<void> hit(String label) => tap(find.text(label), label);

    Future<void> see(String text) async {
      for (
        var i = 0;
        i < 600 && find.textContaining(text).evaluate().isEmpty;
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

    final stories = (await repo.authenticated((api, t) => api.familyStories(t)))
        .items;
    expect(stories.map((s) => s.event).toSet(), hasLength(2));
    expect(stories.map((s) => s.day).toSet(), hasLength(1));
    for (final s in stories) {
      expect(s.primary, isTrue);
      expect(s.target.parent, startsWith('爸爸 · '));
      expect(s.source, startsWith('姥姥 · '));
      expect(s.received, '姥姥的秘密');
    }
    final home = (await repo.authenticated((a, t) => a.localFamilies(t)))
        .items
        .single;
    final rows = (data['rows'] as List).cast<Map<String, dynamic>>();
    final owner = rows.first['author'] as String;
    final original = sha256.convert(base64Decode(rows.first['photo']));
    final folder = await (await getTemporaryDirectory()).createTemp('card-');
    addTearDown(() => folder.delete(recursive: true));
    final output = File('${folder.path}/Copy.pdf');
    bool cancel = true, revoke = false;
    Future<void> withdraw() async {
      final body = CardFrame(
        family: home.familyId,
        member: home.member,
        record: rows.first['id'],
        digest: original.toString(),
        mode: 'yearbook',
      );
      final state = await repo.authenticated((a, t) => a.cardFrame(body, t));
      await repo.authenticated(
        (a, t) => a.cardFrame(
          CardFrame.fromJson(
            body.toJson()..addAll({
              'revision': state.revision,
              'subject': state.subjects.single.key,
              'allow': false,
            }),
          ),
          t,
        ),
      );
    }

    await t.pumpWidget(
      MaterialApp(
        home: PhotoCopies(
          destination: (method, args) async {
            switch (method) {
              case 'pickStories':
                return !cancel;
              case 'writeStory':
                final payload = args as Map;
                if (payload['name'] != 'Copy.pdf') {
                  throw StateError('name');
                }
                await output.writeAsBytes(
                  payload['bytes'] as Uint8List,
                  flush: true,
                );
                if (revoke) {
                  await withdraw();
                }
              case 'finishStories':
                if (args != true && await output.exists()) {
                  await output.delete();
                }
              default:
                throw StateError(method);
            }
            return null;
          },
          yearbook: true,
          owner: owner,
          home: home,
          rows: rows,
          repo: repo,
        ),
      ),
    );
    expect(find.text('封面'), findsNothing);
    await hit('核对本人素材');
    await see('已核对本人素材');
    Future<void> choose() async {
      await tap(find.textContaining('豆豆 · '), '孩子');
      await hit('2025 年');
      expect(find.text('姥姥的秘密'), findsNothing);
      expect(find.text('爸爸的鞋'), findsOneWidget);
      expect(find.text('自己的小帽子'), findsOneWidget);
      expect(find.textContaining('原片 '), findsOneWidget);
    }

    await tap(find.textContaining('暖暖 · '), '另一位孩子');
    await hit('2025 年');
    expect(find.text('原片 4'), findsOneWidget);
    expect(find.text('爸爸的鞋'), findsNothing);
    await choose();
    if (restore) {
      expect(find.text('已选 0 件回忆'), findsOneWidget);
      await hit('爸爸的鞋');
      final other = data['other'] as Map;
      await repo.login(other['phone'], other['password']);
      await t.pump();
      expect(find.text('封面'), findsNothing);
      expect(find.text('爸爸的鞋'), findsNothing);
      return;
    }
    for (final y in ['2025 年', '2024 年']) {
      if (y != '2025 年') await hit(y);
      await tap(find.textContaining('允许年册及打印'), '允许');
      await see('已核对本人素材');
      await choose();
    }
    for (final (index, mode) in ['照片书', '月度片段', '往年对比'].indexed) {
      if (index > 0) await hit(mode);
      if (index == 2) await hit('原片 2');
      await hit('原片 1');
      await hit('爸爸的鞋');
      await hit('自己的小帽子');
      await hit('自己的小帽子');
      await see('已选 ${index == 2 ? 3 : 2} 件回忆');
      expect(find.text('封面'), findsOneWidget);
      if (index == 0) {
        await hit('单独导出打印稿');
        await see('已取消');
        expect(await output.exists(), isFalse);
        cancel = false;
      }
      await hit('单独导出打印稿');
      await see('已另存');
      final bytes = await output.readAsBytes();
      expect(ascii.decode(bytes.take(4).toList()), '%PDF');
      expect(latin1.decode(bytes), isNot(contains('private-location')));
      await link.send(
        'POST',
        '/print/p${phone.substring(7)}$index',
        body: {'pdf': base64Encode(bytes)},
      );
    }
    await hit('原片 2');
    expect(find.textContaining('2024-02-01 · 家人'), findsOneWidget);
    await hit('照片书');
    await hit('原片 1');
    await hit('爸爸的鞋');
    revoke = true;
    await hit('单独导出打印稿');
    await see('已中断');
    expect(await output.exists(), isFalse);
    expect(find.text('封面'), findsNothing);
    expect(find.byType(Image), findsNothing);
    expect(sha256.convert(base64Decode(rows.first['photo'])), original);
    await hit('核对本人素材');
    await see('已核对本人素材');
    await choose();
    await hit('爸爸的鞋');
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pump();
    expect(find.text('封面'), findsNothing);
    expect(find.text('爸爸的鞋'), findsNothing);
  });
}

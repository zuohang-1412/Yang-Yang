import 'dart:ui' as ui;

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
  testWidgets('原片编辑与冷启', (t) async {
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
    Future<void> see(String text) async {
      for (
        var i = 0;
        i < 900 && find.textContaining(text).evaluate().isEmpty;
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
    final rows = (data['rows'] as List).cast<Map<String, dynamic>>();
    final owner = rows.first['author'] as String;
    final original = sha256.convert(base64Decode(rows.first['photo']));
    await t.pumpWidget(
      MaterialApp(
        home: PhotoCopies(owner: owner, home: home, rows: rows, repo: repo),
      ),
    );
    Future<void> select() async {
      for (final row in rows) {
        await tap(find.textContaining(row['id']), '选片');
      }
      await hit('核对原片');
      await see('右侧取景');
    }

    await select();
    const confirm = '已查看原片，确认人物标记完整，仅处理授权齐全的照片';
    if (!restore) {
      await tap(find.textContaining('允许编辑'), '授权');
      await see('撤回编辑');
      await hit('黑白滤镜');
      await hit('修复孤立亮暗点');
      await hit(confirm);
      final save = find.text('保存并对照');
      await Scrollable.ensureVisible(t.element(save), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(save);
      await t.pump();
      expect(find.text('中断处理'), findsOneWidget);
      t.binding.handleAppLifecycleStateChanged(ui.AppLifecycleState.paused);
      t.binding.handleAppLifecycleStateChanged(ui.AppLifecycleState.resumed);
      await t.pump();
      await see('已中断');
      await hit('核对原片');
      await see('撤回编辑');
    }
    await hit(confirm);
    await hit(restore ? '回看副本' : '保存并对照');
    await see('成功 2 张，未完成 1 张');
    await see('非 AI · 非合成');
    await see('黑白 · 亮暗点修复');
    final images = t
        .widgetList<Image>(find.byType(Image))
        .map((im) => im.image)
        .toList();
    final copies = images.whereType<MemoryImage>().toList();
    expect(copies.length, 2);
    expect(
      sha256.convert(
        (images.whereType<ResizeImage>().first.imageProvider as MemoryImage)
            .bytes,
      ),
      original,
    );
    for (final (i, copy) in copies.indexed) {
      final codec = await ui.instantiateImageCodec(copy.bytes);
      final frame = (await codec.getNextFrame()).image;
      expect(frame.width, 40);
      expect(frame.height, 40);
      final pixels = (await frame.toByteData())!.buffer.asUint8List();
      expect(pixels[0], closeTo(20 + i * 5, 2));
      expect(pixels[1], pixels[0]);
      expect(pixels[2], pixels[0]);
      frame.dispose();
      codec.dispose();
    }
    if (restore) {
      final row = rows.first;
      final frame = MovieFrame(
        family: home.familyId,
        member: home.member,
        record: row['id'],
        digest: original.toString(),
      );
      final state = await repo.authenticated((a, t) => a.editPhoto(frame, t));
      await repo.authenticated(
        (a, t) => a.editPhoto(
          MovieFrame(
            family: home.familyId,
            member: home.member,
            record: row['id'],
            digest: original.toString(),
            revision: state.revision,
            subject: state.subjects.single.key,
            allow: false,
          ),
          t,
        ),
      );
      await see('已中断');
      expect(find.byType(Image), findsNothing);
      await hit('核对原片');
      await see('允许编辑');
      await link.send('POST', '/replace/${phone.substring(7)}');
      await see('已中断');
      expect(find.byType(Image), findsNothing);
      await hit('核对原片');
      await see('允许编辑');
      await repo.signOut();
      await repo.login(data['other']['phone'], data['other']['password']);
      await t.pump();
      expect(find.byType(Image), findsNothing);
      await repo.signOut();
    }
  });
}

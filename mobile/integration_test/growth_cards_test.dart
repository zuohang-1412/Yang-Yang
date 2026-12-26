import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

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
  testWidgets('成长卡片与冷启', (t) async {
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
    const native = bool.fromEnvironment('NATIVE_DIRECTORY');
    Future<void> see(String text) async {
      for (
        var i = 0;
        i < (native ? 3000 : 200) &&
            find.textContaining(text).evaluate().isEmpty;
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
    final folder = await (await getTemporaryDirectory()).createTemp('card-');
    addTearDown(() => folder.delete(recursive: true));
    final output = File('${folder.path}/Growth.png');
    bool cancel = true;
    await t.pumpWidget(
      MaterialApp(
        home: PhotoCopies(
          destination: native
              ? null
              : (method, args) async {
                  debugPrint('card fixture $method');
                  switch (method) {
                    case 'pickStories':
                      return !cancel;
                    case 'writeStory':
                      final payload = args as Map;
                      if (payload['name'] != 'Growth.png') {
                        throw StateError('name');
                      }
                      await output.writeAsBytes(
                        payload['bytes'] as Uint8List,
                        flush: true,
                      );
                    case 'finishStories':
                      if (args != true && await output.exists()) {
                        await output.delete();
                      }
                    default:
                      throw StateError(method);
                  }
                  return null;
                },
          cards: true,
          owner: owner,
          home: home,
          rows: rows,
          repo: repo,
        ),
      ),
    );
    Future<void> approve(String mode) async {
      await see('确认$mode');
      if (!restore) {
        await see('允许$mode');
        expect(find.textContaining('允许$mode'), findsNWidgets(2));
        for (int i = 0; i < 2; i++) {
          await tap(find.textContaining('允许$mode'), '同意');
          await see('撤回$mode');
        }
      }
      await see('撤回$mode');
      await hit('已核对人物和用途，确认$mode');
    }

    for (final row in rows) {
      await tap(find.textContaining(row['id']), '选择');
    }
    await hit('核对原片');
    await approve('制卡');
    if (restore) {
      await hit('恢复模板');
      await see('已恢复模板');
      expect(
        t.widget<TextField>(find.byType(TextField).at(2)).controller!.text,
        '会飞的鱼',
      );
    } else {
      await t.enterText(find.byType(TextField).at(1), '三岁生日');
      await t.enterText(find.byType(TextField).at(2), '会飞的鱼');
      await hit('♥');
      final pad = find
          .byType(ColoredBox)
          .evaluate()
          .where(
            (e) => (e.widget as ColoredBox).color == const Color(0xff344650),
          )
          .single;
      await Scrollable.ensureVisible(pad, alignment: 0.5);
      await t.pumpAndSettle();
      await t.drag(find.byWidget(pad.widget), const Offset(70, 8));
      await hit('保存并预览');
      await see('模板已保存');
    }
    if (restore) {
      await t.enterText(find.byType(TextField).at(2), '鱼飞走了');
      await hit('保存并预览');
      await see('模板已保存');
    }
    await t.enterText(find.byType(TextField).last, '舅舅');
    await hit('预览表情包与接收者');
    await see('接收者 · 舅舅');
    await approve('导出');
    if (!native) {
      await hit('生成本机表情包');
      await see('已取消，未另存');
      expect(await output.exists(), isFalse);
      cancel = false;
    }
    await hit('生成本机表情包');
    await see('已另存 Growth.png');
    final image =
        t.widget<Image>(find.byKey(const ValueKey('card-output'))).image
            as MemoryImage;
    if (native) {
      debugPrint('Growth.png SHA-256 ${sha256.convert(image.bytes)}');
      await repo.signOut();
      return;
    }
    final disk = await output.readAsBytes();
    expect(sha256.convert(disk), sha256.convert(image.bytes));
    final codec = await ui.instantiateImageCodec(disk);
    final im = (await codec.getNextFrame()).image;
    expect(im.width, 800);
    final bytes = (await im.toByteData())!;
    expect(bytes.getUint8((300 * 800 + 200) * 4), greaterThan(230));
    expect(bytes.getUint8((300 * 800 + 600) * 4 + 2), greaterThan(230));
    expect(String.fromCharCodes(image.bytes), isNot(contains('eXIf')));
    im.dispose();
    codec.dispose();
    final exported = disk;
    await hit('返回编辑');
    await see('撤回制卡');
    await hit('单独选择桌面轮播');
    await approve('轮播');
    await hit(restore ? '核对轮播选择' : '选入轮播');
    await see(restore ? '已验证轮播选择' : '已单独选入桌面轮播');
    final rotation =
        t.widget<Image>(find.byKey(const ValueKey('card-output'))).image
            as MemoryImage;
    expect(
      sha256.convert(rotation.bytes) == sha256.convert(exported),
      !restore,
    );
    if (!restore) {
      await hit('取消本次操作');
      expect(find.byType(Image), findsNothing);
    } else {
      await hit('返回编辑');
      await see('撤回制卡');
      await hit('移出轮播');
      await see('已移出轮播');
      await hit('单独选择桌面轮播');
      await see('撤回轮播');
      final row = rows.first;
      CardFrame request([String revision = '', String subject = '']) =>
          CardFrame(
            mode: 'compose',
            family: home.familyId,
            member: home.member,
            record: row['id'],
            digest: original.toString(),
            revision: revision,
            subject: subject,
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
      await hit('核对原片');
      await see('允许制卡');
      final changed = Map.of(row)
        ..remove('id')
        ..['photo'] = rows.last['photo'];
      await repo.authenticated(
        (a, t) => a.writePrivateRecords(
          RecordChanges(
            items: [
              RecordUpdate(
                kind: 'diary',
                record: row['id'],
                version: 1,
                payload: jsonEncode(changed),
              ),
            ],
            importing: false,
          ),
          t,
        ),
      );
      await t.pump(const Duration(seconds: 5));
      await t.pumpAndSettle();
      expect(find.byType(Image), findsNothing);
      await repo.signOut();
      await repo.login(data['other']['phone'], data['other']['password']);
      await t.pump();
      expect(find.byType(Image), findsNothing);
      await repo.signOut();
    }
  });
}

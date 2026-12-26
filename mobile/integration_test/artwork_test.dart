import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';
import 'package:yangyang/features/diary_store.dart' show clipChannel;

import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';

import 'package:yangyang/features/artwork.dart';
import 'package:yangyang/features/pickups.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Network extends Transport {
  bool blockRead = false;
  bool offline = false, lose = false;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) {
    if (offline && (method == 'POST' || blockRead)) {
      throw const ApiFailure('network');
    }
    return super.send(method, path, body: body, token: token).then((data) {
      if (lose && method == 'POST' && path.endsWith('/artwork')) {
        lose = false;
        throw const ApiFailure('network');
      }
      return data;
    });
  }
}

Future<XFile?> fixture() async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawColor(const ui.Color(0xffffffff), ui.BlendMode.src);
  (TextPainter(
    text: const TextSpan(
      text: '三棵树',
      style: TextStyle(fontSize: 20, color: Color(0xff224477)),
    ),
    textDirection: TextDirection.ltr,
  )..layout()).paint(canvas, const Offset(8, 8));
  for (final x in [90.0, 140.0, 190.0]) {
    canvas.drawLine(
      Offset(x, 25),
      Offset(x, 56),
      Paint()
        ..strokeWidth = 4
        ..color = const Color(0xff876533),
    );
    canvas.drawCircle(
      Offset(x, 23),
      17,
      Paint()..color = const Color(0xff477750),
    );
  }
  final picture = recorder.endRecording();
  final image = await picture.toImage(240, 60);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  return XFile.fromData(data!.buffer.asUint8List(), name: 'sample.png');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('画作与冷启', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = _Network();
    addTearDown(link.close);
    const n = int.fromEnvironment('ARTWORK_PARENT');
    expect([8611, 8621], contains(n));
    expect(Uri.parse(Transport.origin).host, '127.0.0.1');
    final api = ApiClient(link);
    final repo = IdentityRepository(api, vault);
    Future<SignIn> login(int number) async {
      final d = await link.send('GET', '/fixture/$number');
      return api.login(
        PasswordLogin(
          phone: d['phone'],
          password: d['password'],
          device: d['device'],
        ),
      );
    }

    Future<void> see(String text) async {
      for (
        int i = 0;
        i < 120 && find.textContaining(text).evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.textContaining(text), findsWidgets, reason: text);
    }

    Future<void> hit(String text) async {
      await see(text);
      final f = find.textContaining(text).last;
      await Scrollable.ensureVisible(t.element(f), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    Future<void> open([SignIn? user, bool album = false]) async {
      await t.pumpWidget(const SizedBox());
      if (user != null) await repo.saveSession(user);
      final owner = (await repo.diaryOwner())!;
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ArtworkLink(repo, owner, pick: fixture, fromAlbum: album),
          ),
        ),
      );
      await hit(album ? '画作原件' : '作品集');
    }

    Future<void> check() async {
      await see('创作者 豆豆');
      await see(const bool.fromEnvironment('SEMESTER') ? '记录人 家人$n' : '记录人 阿远');
      await see('2026-01-02');
      await see('这是我们三个');
      for (int i = 0; i < 50 && find.byType(RawImage).evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(t.widget<RawImage>(find.byType(RawImage)).image!.width, 240);
    }

    if (const bool.fromEnvironment('ART_SHARE')) {
      Future<void> pickup(SignIn user) async {
        await t.pumpWidget(const SizedBox());
        await repo.saveSession(user);
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(body: PickupLink(repo, (await repo.diaryOwner())!)),
          ),
        );
        await hit('安排接送');
      }

      if (const bool.fromEnvironment('READ_BACK')) {
        expect(await repo.restore(), isNotNull);
        link.offline = link.blockRead = true;
        await open();
        await see('重新核对');
        expect(find.byType(RawImage), findsNothing);
        link.offline = false;
        await hit('重新核对');
        await see('家人分享的画');
        await open(await login(n));
        await hit('撤回分享');
        await see('请孩子挑选作品');
        await open(await login(n + 2));
        await see('暂无作品');
        return;
      }
      final parent = await login(n);
      final gran = await login(n + 2);
      final other = await login(n + 3);
      final old = (await api.pickups(gran.token)).items.single;
      await pickup(parent);
      await hit('邀请 家人${n + 3}');
      await hit('确认发送本次邀请');
      await see('等待 家人${n + 3}');
      await pickup(other);
      await hit('接受安排');
      await see('虚构云朵园');
      await expectLater(
        api.changePickup(
          PickupRequest(
            requestId: old.requestId,
            revision: old.revision,
            action: 'confirm',
          ),
          gran.token,
        ),
        throwsA(isA<ApiFailure>()),
      );
      await hit('确认已接到孩子');
      await see('不作入园凭证');
      expect(
        (await api.pickups(other.token)).items.single.confirmedAt,
        isNotEmpty,
      );
      await pickup(gran);
      await see('暂无接送安排');
      await open(parent);
      await hit('豆豆');
      await hit('选择照片');
      await see('已选照片');
      await t.enterText(find.byType(TextField).first, '2026-01-02');
      await t.enterText(find.byType(TextField).last, '这是我们三个');
      await hit('保存这幅画');
      await check();
      await hit('请孩子挑选作品');
      await hit('孩子不愿分享');
      expect((await api.artwork(gran.token)).received, isEmpty);
      final art = (await api.artwork(parent.token)).items.single;
      await api.changeArtwork(
        ArtworkRequest(
          requestId: const Uuid().v4(),
          familyId: art.familyId,
          childRef: art.childRef,
          authorizationRef: art.authorizationRef,
          created: '2026-01-03',
          words: '不展示',
          original: art.original,
          remove: false,
        ),
        parent.token,
      );
      await open(parent);
      await see('不展示');
      await see('请孩子挑选作品');
      final top = find.text('请孩子挑选作品').first;
      await Scrollable.ensureVisible(t.element(top), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(top);
      await t.pumpAndSettle();
      await hit('家人${n + 3}');
      await see('预览 · 仅给 家人');
      await hit('请孩子挑选作品');
      expect(find.textContaining('孩子同意，分享'), findsNothing);
      await hit('家人${n + 3}');
      await hit('姥姥');
      await see('预览 · 仅给 姥姥');
      link.lose = true;
      await hit('孩子同意，分享');
      await see('重新核对');
      await hit('重新核对');
      await see('仅分享给 姥姥');
      expect((await api.artwork(other.token)).received, isEmpty);
      await open(gran);
      await see('家人分享的画');
      await see('创作者 豆豆 · 记录人 阿远');
      await see('这是我们三个');
      expect(find.textContaining('不展示'), findsNothing);
      expect(find.text('回看一学期'), findsNothing);
      expect((await api.pickups(gran.token)).items, isEmpty);
      final result = await api.artwork(gran.token);
      expect(result.items, isEmpty);
      expect(result.received.single.words, art.words);
      await repo.saveSession(other);
      await t.pump();
      expect(find.byType(RawImage), findsNothing);
      await open(gran);
      await see('家人分享的画');
      return;
    }
    if (const bool.fromEnvironment('READ_BACK')) {
      expect(await repo.restore(), isNotNull);
      await open();
      await check();
      await hit('删除原件');
      await hit('同时删除');
      await see('暂无作品');
      await hit('照片相册');
      await see('暂无作品');
      if (!const bool.fromEnvironment('SEMESTER')) return;
      final session = await login(n);
      final kids = (await api.artwork(session.token)).children;
      final kid = kids.firstWhere((c) => c.childName == '豆豆');
      final other = kids.firstWhere((c) => c.childName == '暖暖');
      final source = await (await fixture())!.readAsBytes();
      // IHDR 后加入含虚构位置的有效 tEXt 块。
      final original = base64Encode([
        ...source.take(33),
        ...base64Decode('AAAAFnRFWHRMb2NhdGlvbgBmaWN0aW9uYWwtR1BTB2ZcEA=='),
        ...source.skip(33),
      ]);
      expect(latin1.decode(base64Decode(original)), contains('fictional-GPS'));
      Future<ArtworkRequest> add(
        EnrollmentChild c,
        String date,
        String words,
      ) async {
        final r = ArtworkRequest(
          requestId: const Uuid().v4(),
          familyId: c.familyId,
          childRef: c.childRef,
          authorizationRef: c.authorizationRef,
          created: date,
          words: words,
          original: original,
          remove: false,
        );
        await api.changeArtwork(r, session.token);
        return r;
      }

      final a = await add(kid, '2025-09-01', '甲<script>');
      await add(kid, '2026-01-31', '乙');
      await add(kid, '2026-02-01', '春天秘密');
      await add(other, '2025-12-01', '另一人秘密');
      await add(kid, '2025-08-31', '暑假秘密');
      await open(session);
      await hit('回看一学期');
      await hit('豆豆');
      await hit('2025 秋');
      Future<void> preview() async {
        await see('孩子同意');
        expect(find.byType(CheckboxListTile), findsNWidgets(2));
        for (final f in [
          find.byType(CheckboxListTile).first,
          find.byType(CheckboxListTile).last,
        ]) {
          await Scrollable.ensureVisible(t.element(f), alignment: 0.5);
          await t.pumpAndSettle();
          await t.tap(f);
          await t.pumpAndSettle();
        }
        // iOS 在滚到第二幅时可能已回收列表顶部的按钮。
        Scrollable.of(t.element(find.byType(CheckboxListTile).last)).position
            .jumpTo(0);
        await t.pumpAndSettle();
        await hit('预览已选 · 2');
        await see('导出预览 · 2');
        expect(find.textContaining('秘密'), findsNothing);
      }

      await preview();
      await hit('取消预览');
      await see('预览已选 · 0');
      final dir = await Directory.systemTemp.createTemp('portfolio');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/Copy.html');
      String mode = 'save';
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(clipChannel, (call) async {
        if (call.method == 'pickStories') return mode != 'cancel';
        if (call.method == 'writeStory') {
          if (call.arguments['name'] != 'Copy.html') {
            throw StateError('文件名不符');
          }
          await file.writeAsBytes(
            call.arguments['bytes'] as Uint8List,
            flush: true,
          );
          if (mode == 'fail') throw PlatformException(code: 'write');
        }
        if (call.method == 'finishStories' &&
            call.arguments == false &&
            await file.exists()) {
          await file.delete();
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(clipChannel, null));
      await preview();
      await hit('选择文件夹');
      await see('已导出');
      final html = await file.readAsString();
      for (final text in [
        '甲&lt;script&gt;',
        '乙',
        '豆豆',
        '家人$n',
        '2025-09-01',
        '2026-01-31',
      ]) {
        expect(html, contains(text));
      }
      for (final text in ['秘密', a.requestId, a.childRef, '<script>', '暖暖']) {
        expect(html, isNot(contains(text)));
      }
      final images = RegExp('base64,([^"]+)').allMatches(html);
      expect(images.length, 2);
      for (final image in images) {
        final bytes = base64Decode(image.group(1)!);
        expect(latin1.decode(bytes), isNot(contains('eXIf')));
        expect(latin1.decode(bytes), isNot(contains('fictional-GPS')));
        final codec = await ui.instantiateImageCodec(bytes);
        final frame = await codec.getNextFrame();
        expect(frame.image.width, 240);
        expect(frame.image.height, 60);
        frame.image.dispose();
        codec.dispose();
      }
      await file.delete();
      mode = 'cancel';
      await preview();
      await hit('选择文件夹');
      await see('已取消导出');
      expect(await file.exists(), isFalse);
      mode = 'fail';
      await preview();
      await hit('选择文件夹');
      await see('未完成');
      expect(await file.exists(), isFalse);
      await hit('重新核对');
      await preview();
      link.blockRead = true;
      link.offline = true;
      await hit('选择文件夹');
      await see('未完成');
      link.blockRead = false;
      link.offline = false;
      await hit('重新核对');
      await preview();
      await api.changeArtwork(
        ArtworkRequest.fromJson({...a.toJson(), 'remove': true}),
        session.token,
      );
      mode = 'save';
      if (find.textContaining('选择文件夹').evaluate().isNotEmpty) {
        await hit('选择文件夹');
      }
      await t.pump(const Duration(seconds: 4));
      expect(find.textContaining('导出预览'), findsNothing);
      expect(await file.exists(), isFalse);
      await open(session);
      await hit('回看一学期');
      await hit('暖暖');
      await hit('2025 秋');
      await hit('孩子同意');
      await hit('预览已选 · 1');
      await see('导出预览 · 1');
      await link.send(
        'POST',
        '/fixture/expire/${other.authorizationRef}',
        body: {},
      );
      if (find.textContaining('选择文件夹').evaluate().isNotEmpty) {
        await hit('选择文件夹');
      }
      await t.pump(const Duration(seconds: 4));
      expect(find.textContaining('导出预览'), findsNothing);
      expect(await file.exists(), isFalse);
      await open(session);
      await hit('回看一学期');
      await hit('豆豆');
      await hit('2025 秋');
      await hit('孩子同意');
      await hit('预览已选 · 1');
      await see('导出预览 · 1');
      await repo.saveSession(await login(n + 2));
      await t.pump();
      expect(find.byType(RawImage), findsNothing);
      await open();
      await see('暂无作品');
      expect(find.text('回看一学期'), findsNothing);
      return;
    }
    final parent = await login(n);
    await open(parent);
    await hit('豆豆');
    await hit('选择照片');
    await see('已选照片');
    await t.enterText(find.byType(TextField).first, '2026-01-02');
    await t.enterText(find.byType(TextField).last, '这是我们三个');
    link.offline = true;
    await hit('保存这幅画');
    await see('重新核对');
    link.offline = false;
    await hit('重新核对');
    link.lose = true;
    await hit('保存这幅画');
    await see('重新核对');
    expect(link.lose, isFalse);
    await hit('重新核对');
    await check();
    final id = (await api.artwork(parent.token)).items.single.requestId;
    await open(null, true);
    await see(id);
    await hit('作品集');
    await check();
    final first = await login(n + 2);
    expect((await api.pickups(first.token)).items.single.place, '虚构云朵园');
    await repo.saveSession(first);
    await t.pump();
    expect(find.byType(RawImage), findsNothing);
    expect(find.textContaining('这是我们三个'), findsNothing);
    await open();
    await see('暂无作品');
    expect((await api.artwork(first.token)).items, isEmpty);
    await open(parent);
    await check();
  });
}

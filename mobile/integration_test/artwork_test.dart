import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';

import 'package:yangyang/features/artwork.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Network extends Transport {
  bool offline = false, lose = false;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) {
    if (offline && method == 'POST') throw const ApiFailure('network');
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
      await see('记录人 阿远');
      await see('2026-01-02');
      await see('这是我们三个');
      for (int i = 0; i < 50 && find.byType(RawImage).evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(t.widget<RawImage>(find.byType(RawImage)).image!.width, 240);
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

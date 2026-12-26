import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';

import 'package:yangyang/features/enrollment.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Network extends Transport {
  bool offline = false;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) {
    if (offline) throw const ApiFailure('network');
    return super.send(method, path, body: body, token: token);
  }
}

Future<XFile?> fixture() async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawColor(const ui.Color(0xffffffff), ui.BlendMode.src);
  (TextPainter(
    text: const TextSpan(
      text: '虚构接种凭证 253',
      style: TextStyle(fontSize: 20, color: Color(0xff224477)),
    ),
    textDirection: TextDirection.ltr,
  )..layout()).paint(canvas, const Offset(8, 8));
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
  testWidgets('单项凭证与冷启', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = _Network();
    addTearDown(link.close);
    const n = int.fromEnvironment('ENROLLMENT_PARENT');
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

    Future<void> open([SignIn? user]) async {
      await t.pumpWidget(const SizedBox());
      if (user != null) await repo.saveSession(user);
      final owner = (await repo.diaryOwner())!;
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(body: EnrollmentLink(repo, owner, pick: fixture)),
        ),
      );
      await hit('入园资料清单');
    }

    Future<void> proof() async {
      await see('收到的凭证');
      for (int i = 0; i < 50 && find.byType(RawImage).evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.byType(RawImage), findsOneWidget);
      expect(t.widget<RawImage>(find.byType(RawImage)).image!.width, 240);
      expect(find.textContaining('虚构体检'), findsNothing);
      expect(find.textContaining('2027-03-01'), findsNothing);
    }

    if (const bool.fromEnvironment('READ_BACK')) {
      expect(await repo.restore(), isNotNull);
      await open();
      await proof();
      await repo.saveSession(await login(n + 2));
      await t.pump();
      expect(find.byType(RawImage), findsNothing);
      await open();
      await see('暂无可见资料');
      return;
    }
    final parent = await login(n);
    await open(parent);
    await hit('豆豆');
    Future<void> add(String text) async {
      await t.enterText(find.byType(TextField), text);
      await hit('仅自己保存');
      await see(text);
    }

    await add('虚构体检保密');
    await hit('截止日');
    await add('2027-03-01');
    await hit('接种凭证');
    await hit('选择凭证图片');
    await see('移除图片');
    await hit('仅自己保存');
    await see('豆豆 · 接种凭证');
    final first = await login(n + 2);
    expect((await api.pickups(first.token)).items.single.place, '虚构云朵园');
    await open(first);
    await see('暂无可见资料');
    await open(parent);
    final who = '预览给 家人${n + 3}';
    await hit('预览给 家人${n + 2}');
    await see('单项预览 · 豆豆的接种凭证');
    await hit(who);
    expect(find.textContaining('仅限 家人${n + 2}'), findsNothing);
    final other = find.textContaining(who).first;
    await Scrollable.ensureVisible(t.element(other), alignment: .5);
    await t.pumpAndSettle();
    await t.tap(other);
    await see('单项预览 · 豆豆的体检');
    expect(find.textContaining('单项预览 · 豆豆的接种凭证'), findsNothing);
    await hit('取消预览');
    final second = await login(n + 3);
    expect((await api.enrollment(second.token)).items, isEmpty);
    await hit(who);
    await hit('授权并发送这一项');
    await see('撤回授权');
    final row = (await api.enrollment(parent.token)).items
        .singleWhere((r) => r.reader.isNotEmpty);
    final target = (await api.careOptions(parent.token)).items.single.recipients
        .singleWhere((r) => r.nickname == '家人${n + 3}');
    EnrollmentRequest op(int rev, String action) => EnrollmentRequest(
      requestId: row.requestId,
      authorizationRef: row.authorizationRef,
      childRef: row.childRef,
      familyId: row.familyId,
      revision: rev,
      action: action,
      recipientRef: target.memberRef,
    );
    await expectLater(
      api.changeEnrollment(op(1, 'share'), parent.token),
      throwsA(isA<ApiFailure>()),
    );
    expect(
      (await api.enrollment(second.token)).items.single.content,
      row.content,
    );
    expect((await api.pickups(second.token)).items, isEmpty);
    await open(first);
    await see('暂无可见资料');
    await open(second);
    await proof();
    link.offline = true;
    await see('无法核对');
    expect(find.byType(RawImage), findsNothing);
    link.offline = false;
    await proof();
    await api.changeEnrollment(op(2, 'revoke'), parent.token);
    await see('暂无可见资料');
    expect(find.byType(RawImage), findsNothing);
    await expectLater(
      api.changeEnrollment(op(1, 'share'), parent.token),
      throwsA(isA<ApiFailure>()),
    );
    await open(parent);
    await hit(who);
    await hit('授权并发送这一项');
    await see('撤回授权');
    await open(second);
    await proof();
  });
}

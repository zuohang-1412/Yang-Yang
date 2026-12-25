import 'package:uuid/uuid.dart';
import 'package:yangyang/features/medicine.dart';

import 'dart:ui' as ui;

import 'package:flutter/services.dart';

import 'accounts.dart';

import 'dart:io';

import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Link extends Transport {
  bool offline = false;

  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) throw const ApiFailure('network');
    final result = await super.send(method, path, body: body, token: token);
    if (path.endsWith('/outbound')) throw const ApiFailure('network');
    return result;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('药盒入库', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = _Link();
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
    Future<void> hit(String label) async {
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle();
      await t.pump(const Duration(milliseconds: 400));
      final f = find.text(label);
      if (label.startsWith('登记出库') && f.evaluate().isEmpty) {
        await t.scrollUntilVisible(
          f,
          300,
          scrollable: find.byType(Scrollable).first,
        );
      }
      for (var i = 0; i < 60 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(f, findsWidgets, reason: label);
      await Scrollable.ensureVisible(t.element(f.last), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(f.last);
      await t.pumpAndSettle();
    }

    Future<void> see(String text) async {
      for (
        var i = 0;
        i < 100 &&
            find.textContaining(text, skipOffstage: false).evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(
        find.textContaining(text, skipOffstage: false),
        findsWidgets,
        reason: text,
      );
    }

    final base = Platform.isAndroid ? '1390022161' : '1390022165';
    final a = '${base}1', b = '${base}2';
    const cold = bool.fromEnvironment('READ_BACK');
    if (!cold && !const bool.fromEnvironment("REUSE")) {
      await testAccount(repo, a, '小禾');
    }
    final api = ApiClient(link);

    final owner = (await repo.diaryOwner())!;
    Future<TodoBoard> board() =>
        repo.authenticated((api, t) => api.todoBoard(t));
    if ((await board()).people.isEmpty) {
      final peer = await testSession(api, b, "虚构阿远");
      final invite = await api.invitePartner(
        PartnerRequest(
          yangyangId: owner,
          requestId: const Uuid().v4(),
          intent: 'new_family',
        ),
        peer.token,
      );
      await repo.authenticated(
        (api, t) => api.acceptPartner(
          InvitationAction(invitationId: invite.invitationId),
          t,
        ),
      );
    }

    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await hit('家人');
    await hit('家庭药箱');
    final now = DateTime.now();
    String day(int offset) => DateTime.utc(
      now.year,
      now.month,
      now.day + offset,
    ).toIso8601String().split('T').first;
    if (cold) {
      await see("撤销本会话药箱权限");
      await see('虚构样本');
      await see('批号 B · 上层 · 12盒\n有效期至 待核对');
      await see('批号 A · 上层 · 11盒\n有效期至 2028-02-29');
      expect(
        find.textContaining('虚构样本', skipOffstage: false),
        findsNWidgets(4),
      );
      for (final entry in {
        'B': '日期待核对',
        'C': '临期',
        'D': '已过期',
        'A': expiryStatus('2028-02-29', now),
      }.entries) {
        final tile = find.ancestor(
          of: find.textContaining('批号 ${entry.key} ·', skipOffstage: false),
          matching: find.byType(ListTile, skipOffstage: false),
        );
        expect(
          find.descendant(
            of: tile,
            matching: find.textContaining(entry.value, skipOffstage: false),
            skipOffstage: false,
          ),
          findsOneWidget,
        );
      }
      link.offline = true;
      await hit('撤销本会话药箱权限');
      await see('请联网');
      expect(find.textContaining('虚构样本', skipOffstage: false), findsNothing);
      link.offline = false;
      await hit('重新核对');
      await see('批号 A · 上层 · 11盒\n有效期至 2028-02-29');
      await hit('撤销本会话药箱权限');
      await see('授权本会话查看');
      expect(find.textContaining('虚构样本', skipOffstage: false), findsNothing);
      return;
    }
    await hit('授权本会话查看和登记本人药箱');
    await see('核对入库信息');
    await hit('片');
    await hit('盒');
    addTearDown(() => MedicineScreen.testPhoto = null);
    for (final clear in [true, false]) {
      MedicineScreen.testPhoto = () => ticket(clear);
      await hit('选择药盒照片识别有效期');
      await see(clear ? '请对照包装核对日期' : '日期待核对，可手填');
      final inputs = find.byType(TextField);
      final values = ['虚构样本', '10片', clear ? 'A' : 'B', '上层', '12'];
      for (var i = 0; i < 5; i++) {
        await t.enterText(inputs.at(i), values[i]);
      }
      await hit('核对入库信息');
      await see(clear ? '有效期至 2028-02-29' : '有效期至 待核对');
      await hit('确认入库');
      await see('已入库');
    }
    for (final lot in ['C', 'D']) {
      final values = [
        '虚构样本',
        '10片',
        lot,
        '下层',
        '12',
        day(lot == 'C' ? 10 : -1),
      ];
      for (var i = 0; i < values.length; i++) {
        await t.enterText(find.byType(TextField).at(i), values[i]);
      }
      await hit('核对入库信息');
      await hit('确认入库');
      await see('批号 $lot · 下层');
    }
    for (final cancel in [true, false]) {
      await hit('登记出库 · 批号 A');
      await see('本批余量 12盒');
      await t.enterText(find.byType(TextField).first, '1');
      await hit('核对出库信息');
      await see('领走 1盒，剩余 11盒');
      if (cancel) {
        await hit('取消出库');
        await see('批号 A · 上层 · 12盒');
      } else {
        await hit('确认出库');
        await see('请联网重新核对权限和出库结果');
        await hit('重新核对');
        await see('批号 A · 上层 · 11盒');
        await see('批号 B · 上层 · 12盒');
      }
    }
  });
}

Future<Uint8List> ticket(bool clear) async {
  const scale = 2;
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder)
    ..scale(scale.toDouble())
    ..drawColor(const ui.Color(0xffffffff), ui.BlendMode.src);
  var y = 50.0;
  for (final line in [
    'SAMPLE BOX',
    clear ? 'EXP 2028-02-29' : 'EXP 2028-##-##',
  ]) {
    final painter = TextPainter(
      text: TextSpan(
        text: line,
        style: const TextStyle(fontSize: 44, color: ui.Color(0xff000000)),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    painter.paint(canvas, Offset(32, y));
    painter.dispose();
    y += 92;
  }
  final picture = recorder.endRecording();
  final image = await picture.toImage(800 * scale, 680 * scale);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  return bytes!.buffer.asUint8List();
}

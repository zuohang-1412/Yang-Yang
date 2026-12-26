import 'package:yangyang/features/opened_medicine.dart';
import 'package:crypto/crypto.dart';
import 'package:uuid/uuid.dart';
import 'package:yangyang/features/medicine.dart';

import 'dart:ui' as ui;

import 'package:flutter/services.dart';

import 'accounts.dart';

import 'dart:io' show Platform;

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
      if ((label.startsWith('登记出库') || label.startsWith('核对批号')) &&
          f.evaluate().isEmpty) {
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

    final base = const String.fromEnvironment('PHONE').isEmpty
        ? (Platform.isAndroid ? '1390022161' : '1390022165')
        : const String.fromEnvironment('PHONE').substring(0, 10);
    final a = '${base}1', b = '${base}2';
    const cold = bool.fromEnvironment('READ_BACK');
    if (!cold && !const bool.fromEnvironment("REUSE")) {
      await testAccount(repo, a, '小禾');
    }
    final api = ApiClient(link);

    final owner = (await repo.diaryOwner())!;
    Future<TodoBoard> board() =>
        repo.authenticated((api, t) => api.todoBoard(t));
    final token = (await vault.read(key: IdentityRepository.sessionKey))!;
    final digest = sha256.convert(token.codeUnits).toString();
    const marker = 'integration.medicine.session';
    if (cold) {
      expect(await vault.read(key: marker), digest);
    } else {
      await vault.write(key: marker, value: digest);
    }
    SignIn? peer;
    if ((await board()).people.isEmpty) {
      peer = await testSession(api, b, "虚构阿远");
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
    Future<void> reviewOpening() async {
      Future<List<Map<String, dynamic>>> facts() => repo.medication(
        'self',
        '本人',
        IdentityRepository.sessionRevision.value,
        () => true,
      );
      final before = await facts();
      await hit('开封药品核对');
      await see('本地索引');
      if (!cold) {
        await hit('核对批号 B');
        await see('盒装有效期至 待核对');
        await see('开封日 待核对');
        await hit('返回检索');
        await hit('核对批号 A');
        await see('盒装有效期至 2028-02-29');
        for (final e in {
          '开封日': day(-2),
          '开封后截止日': day(3),
          '英文名': 'Mock Sample',
          '别名': '虚构小盒',
          '说明书来源': '虚构纸本',
          '批准信息来源': '虚构登记处',
          '地区': '虚构区',
          '资料日期': day(-3),
        }.entries) {
          await t.enterText(find.byKey(ValueKey(e.key)), e.value);
        }
        await hit('确认保存核对信息');
        await see('虚构纸本');
        await hit('已回原机构复查，按月再核对');
        await see('下次复查 ${nextReview(day(0))}');
        await hit('返回检索');
      }
      for (final q in ['虚构样本', 'mock SAMPLE', '小盒']) {
        await t.enterText(find.byKey(const ValueKey('medicine-search')), q);
        await see(q == '虚构样本' ? '找到 4 批' : '找到 1 批');
      }
      await hit('核对批号 A');
      for (final value in [
        '虚构登记处',
        '虚构纸本',
        '开封日 ${day(-2)}',
        '开封后截止日 ${day(3)}',
        '下次复查 ${nextReview(day(0))}',
        '11盒',
      ]) {
        await see(value);
      }
      await hit('返回检索');
      await hit('返回入库');
      expect(await facts(), before);
    }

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
      await reviewOpening();
      await hit('单独授权药箱');
      await see('批号 公开批 · 盒内 · 1盒');
      expect(find.textContaining('未授权批', skipOffstage: false), findsNothing);
      await t.enterText(find.byType(TextField).first, '共用别名');
      await see('获准批次中找到 1 批');
      await hit('返回本人药箱');
      await see('批号 A · 上层 · 11盒');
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
      await repo.signOut();
      await testAccount(repo, '${base}3', '虚构新成员');
      final other = await testSession(api, '${base}4', '虚构同伴');
      final invitation = await api.invitePartner(
        PartnerRequest(
          yangyangId: (await repo.diaryOwner())!,
          requestId: const Uuid().v4(),
          intent: 'new_family',
        ),
        other.token,
      );
      await repo.authenticated(
        (api, t) => api.acceptPartner(
          InvitationAction(invitationId: invitation.invitationId),
          t,
        ),
      );
      await t.pumpAndSettle();
      expect(await repo.diaryOwner(), isNot(owner));
      expect(find.textContaining('共用别名', skipOffstage: false), findsNothing);
      final home = (await repo.authenticated((api, t) => api.myFamilies(t)))
          .items
          .single;
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(home: MedicineScreen(home)),
        ),
      );
      await hit('单独授权药箱');
      await see('暂无获准查看的药品');
      await hit('返回本人药箱');
      await hit('授权本会话查看和登记本人药箱');
      await hit('开封药品核对');
      await see('找到 0 批');
      for (final q in ['虚构样本', 'Mock Sample', '虚构小盒', '共用别名']) {
        await t.enterText(find.byKey(const ValueKey('medicine-search')), q);
        await see('找到 0 批');
      }
      expect(find.textContaining('虚构纸本', skipOffstage: false), findsNothing);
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
    await reviewOpening();
    expect(peer, isNotNull, reason: '首轮须使用独立家庭和两个可信会话');
    if (peer case final SignIn peer) {
      final member = peer.profile.yangyangId;
      final family = (await api.myFamilies(peer.token)).items.single;
      final key = CabinetKey(
        actor: member,
        family: family.familyId,
        roster: family.rosterVersion,
      );
      Future<CabinetBoard> peerViews() => api.medicineViews(key, peer.token);
      final initial = await peerViews();
      expect(initial.received, isEmpty);
      await hit('单独授权药箱');
      await see('暂无获准查看的药品');
      await hit('授权查看 虚构样本 · 10片 · 批号 A · 上层');
      await hit('选择 虚构阿远 · $member');
      await t.enterText(find.byType(TextField).last, initial.code);
      await hit('确认只读授权给 $member · ${initial.code}');
      await see('已授权本批只读');
      final only = (await peerViews()).received.single;
      expect(only.item.lot, 'A');
      expect(only.item.thousandths, 11000);
      await hit('撤回查看 · 批号 A');
      await see('已撤回查看权限');
      expect((await peerViews()).received, isEmpty);
      final mine = await repo.authenticated(
        (api, t) => api.medicineViews(
          CabinetKey(
            actor: owner,
            family: family.familyId,
            roster: family.rosterVersion,
          ),
          t,
        ),
      );
      final permission = await api.changeCabinet(
        CabinetChange(
          actor: member,
          family: family.familyId,
          roster: family.rosterVersion,
          version: initial.version,
          enabled: true,
        ),
        peer.token,
      );
      final batches = [
        for (final lot in ['公开批', '未授权批'])
          MedicineBatch(
            request: const Uuid().v4(),
            name: '虚构共享包装',
            specification: '5克',
            lot: lot,
            location: '盒内',
            unit: '盒',
            thousandths: 1000,
            expiry: lot == '公开批' ? '' : '2020-01-01',
          ),
      ];
      for (final batch in batches) {
        await api.medicineIntake(
          MedicineEntry(
            actor: member,
            family: family.familyId,
            roster: family.rosterVersion,
            version: permission.version,
            batch: batch,
          ),
          peer.token,
        );
      }
      Future<CabinetBoard> share(int version) => api.allowMedicine(
        AllowMedicine(
          sourceCode: initial.code,
          actor: member,
          family: family.familyId,
          roster: family.rosterVersion,
          version: version,
          batch: batches.first.request,
          recipient: owner,
          code: mine.code,
        ),
        peer.token,
      );
      final active = await share(permission.version);
      await hit('重新核对授权');
      await see('批号 公开批 · 盒内 · 1盒');
      expect(find.textContaining('未授权批', skipOffstage: false), findsNothing);
      expect(find.textContaining('登记出库', skipOffstage: false), findsNothing);
      await t.enterText(find.byType(TextField).first, '未授权批');
      await see('获准批次中找到 0 批');
      await t.enterText(find.byType(TextField).first, '虚构共享包装');
      await see('获准批次中找到 1 批');
      await t.enterText(find.byType(TextField).first, '');
      Future<void> indexShared() async {
        await hit('本机检索名 · 公开批');
        await t.enterText(find.byKey(const ValueKey('shared-en')), 'SharedBox');
        await t.enterText(find.byKey(const ValueKey('shared-alias')), '共用别名');
        await hit('只保存本机检索名');
        await see('SharedBox · 共用别名');
        for (final q in ['sharedBOX', '共用别名']) {
          await t.enterText(find.byType(TextField).first, q);
          await see('获准批次中找到 1 批');
          expect(find.textContaining('核对批号'), findsNothing);
          expect(find.textContaining('未授权批'), findsNothing);
        }
      }

      await indexShared();
      link.offline = true;
      await hit('重新核对授权');
      await see('请联网重新核对授权');
      expect(find.textContaining('虚构共享包装', skipOffstage: false), findsNothing);
      link.offline = false;
      final revoked = await api.withdrawMedicine(
        WithdrawMedicine(
          actor: member,
          family: family.familyId,
          roster: family.rosterVersion,
          version: active.version,
          ref: active.sent.single.ref,
        ),
        peer.token,
      );
      await hit('重新核对');
      await see('暂无获准查看的药品');
      expect(find.textContaining('虚构共享包装', skipOffstage: false), findsNothing);
      expect(find.textContaining('SharedBox'), findsNothing);
      await share(revoked.version);
      await hit('重新核对授权');
      await see('批号 公开批 · 盒内 · 1盒');
      await t.enterText(find.byType(TextField).first, '共用别名');
      await see('获准批次中找到 0 批');
      await t.enterText(find.byType(TextField).first, '');
      await indexShared();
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

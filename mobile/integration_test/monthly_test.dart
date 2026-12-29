import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/services.dart' show Clipboard;
import 'package:crypto/crypto.dart';

import 'accounts.dart';

import 'package:yangyang/features/diary.dart' show syncPreview;
import 'package:yangyang/features/diary_store.dart' show diaryRows;

import 'dart:async';

import 'package:uuid/uuid.dart';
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
  Completer<void>? hold;
  final arrived = Completer<void>();
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) throw const ApiFailure('network');
    final result = await super.send(method, path, body: body, token: token);
    if (path == '/v1/questions/monthly' && hold != null) {
      if (!arrived.isCompleted) arrived.complete();
      await hold!.future;
    }
    return result;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('家人页两人月报、冷启和撤权', (t) async {
    const fixture = int.fromEnvironment('YY_FIXTURE');
    const sent = bool.fromEnvironment('YY_SENT');
    if (sent) FlutterSecureStorage.setMockInitialValues({});
    final vault = FlutterSecureStorage(
      aOptions: AndroidOptions(storageNamespace: 'monthly$fixture'),
      iOptions: IOSOptions(
        accountName: 'monthly$fixture',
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
      for (var i = 0; i < 60 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(f, findsWidgets, reason: label);
      await Scrollable.ensureVisible(t.element(f.last), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(f.last);
      await t.pumpAndSettle();
      for (
        var i = 0;
        i < 80 && find.text('正在核对伴侣权限').evaluate().isNotEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 80));
      }
      await t.pumpAndSettle();
    }

    expect(fixture, inInclusiveRange(1000, 9999));
    final suffix = '318$fixture';
    const cold = bool.fromEnvironment('READ_BACK');
    final peerLink = Transport();
    addTearDown(peerLink.close);
    final api = ApiClient(peerLink);
    Future<void> start() async {
      await t.pumpWidget(
        UncontrolledProviderScope(container: c, child: const YangYangApp()),
      );
      await t.pumpAndSettle();
    }

    if (cold) {
      expect(
        await vault.containsKey(key: IdentityRepository.sessionKey),
        isTrue,
      );
      await start();
      await hit('家人');
      await hit('家庭管理');
      await hit('两人月报');
      await hit('预览月报');
      expect(find.textContaining('心愿 1 · 问答 0 · 合影 1'), findsOneWidget);
      await repo.signOut();
      await testAccount(repo, '139${suffix}3', '虚构小星');
      await t.pumpAndSettle();
      expect(find.textContaining('虚构踏青'), findsNothing);
      return;
    }
    final phone = '139${suffix}1';
    final owner = (await testAccount(repo, phone, '虚构禾')).profile.yangyangId;

    final author = await testSession(api, '139${suffix}2', '虚构小雨');
    if ((await api.myFamilies(author.token)).items.isEmpty) {
      final invitation = await api.invitePartner(
        PartnerRequest(
          yangyangId: owner,
          requestId: const Uuid().v4(),
          intent: 'new_family',
        ),
        author.token,
      );
      await repo.authenticated(
        (a, t) => a.acceptPartner(
          InvitationAction(invitationId: invitation.invitationId),
          t,
        ),
      );
    }

    final h = (await api.localFamilies(author.token)).items.single;
    final scope = PhotoScope(family: h.familyId, member: h.member);
    final board = await api.dailyQuestion(scope, author.token);
    Future<void> answer() async {
      await api.chooseQuestion(
        QuestionChoice(
          family: h.familyId,
          member: h.member,
          relation: board.relation,
          day: board.day,
          action: 'answer',
          answer: '一起赏花',
        ),
        author.token,
      );
    }

    await answer();
    final own = await repo.authenticated(
      (a, t) async => (await a.localFamilies(t)).items.single,
    );
    await repo.authenticated(
      (a, t) => a.chooseQuestion(
        QuestionChoice(
          family: h.familyId,
          member: own.member,
          relation: board.relation,
          day: board.day,
          action: 'answer',
          answer: '我的秘密',
        ),
        t,
      ),
    );
    final ref = const Uuid().v4();
    WishEdit wish(String member, String action, int revision) => WishEdit(
      family: h.familyId,
      member: member,
      relation: board.relation,
      ref: ref,
      action: action,
      revision: revision,
      title: '虚构踏青',
      day: board.day,
    );
    await api.coupleWishes(wish(h.member, 'add', 0), author.token);
    await api.coupleWishes(wish(h.member, 'plan', 0), author.token);
    await repo.authenticated(
      (a, t) => a.coupleWishes(wish(own.member, 'accept', 1), t),
    );
    await api.coupleWishes(wish(h.member, 'finish', 2), author.token);

    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawColor(const ui.Color(0xffff0000), ui.BlendMode.src);
    canvas.drawRect(
      const ui.Rect.fromLTWH(64, 0, 32, 64),
      ui.Paint()..color = const ui.Color(0xff00ff00),
    );
    final picture = recorder.endRecording();
    final source = await picture.toImage(96, 64);
    picture.dispose();
    final raw = (await source.toByteData(format: ui.ImageByteFormat.png))!;
    source.dispose();
    final png = base64Encode(
      raw.buffer.asUint8List(raw.offsetInBytes, raw.lengthInBytes),
    );
    final target = (await api.coupleBoard(scope, author.token)).devices.single;
    final photo = await api.changeCouple(
      CoupleChange(
        family: h.familyId,
        member: h.member,
        asset: const Uuid().v4(),
        target: target.target,
        recipient: target.member,
        version: 0,
        access: 'preview',
        data: png,
        digest: sha256.convert(base64Decode(png)).toString(),
        relation: board.relation,
      ),
      author.token,
    );
    Future<MonthlyBoard> peer(String action, [MonthlyItem? item]) =>
        api.monthlyReport(
          MonthlyRequest(
            family: h.familyId,
            member: h.member,
            relation: board.relation,
            month: board.day.substring(0, 7),
            action: action,
            source: item?.source ?? '',
            revision: item?.revision ?? 0,
          ),
          author.token,
        );
    if (sent) {
      // Same day, opposite directions. Only the sender's own diary can
      // identify the second preview. Do not grant a download to the sender.
      final id = (await repo.diaryOwner())!;
      await diaryRows(
        id,
        appendActive: () => true,
        append: {
          'author': id,
          'journalFamily': h.familyId,
          'kind': '时光日记',
          'subject': '自己',
          'body': '虚构私密',
          'time': DateTime.now()
              .subtract(const Duration(days: 1))
              .toIso8601String(),
          'photo': png,
          'photoHash': sha256.convert(utf8.encode(png)).toString(),
        },
      );
      final bytes = await syncPreview(base64Decode(png));
      final second = await repo.authenticated((a, t) async {
        final board = await a.coupleBoard(
          PhotoScope(family: h.familyId, member: own.member),
          t,
        );
        final d = board.devices.single;
        return a.changeCouple(
          CoupleChange(
            family: h.familyId,
            member: own.member,
            asset: const Uuid().v4(),
            target: d.target,
            recipient: d.member,
            version: 0,
            access: 'preview',
            data: base64Encode(bytes),
            digest: sha256.convert(bytes).toString(),
            relation: board.relation,
          ),
          t,
        );
      });
      final photos = (await peer('list')).items
          .where((i) => i.source.contains('/photo/'))
          .toList();
      expect(photos, hasLength(2));
      final idx = photos.indexWhere((i) => i.source.contains(second.asset));
      await peer('agree', photos[idx]);
      await start();
      await hit('家人');
      await hit('家庭管理');
      await hit('两人月报');
      Future<void> select(String text) async {
        final finder = find.text(text).at(idx);
        await Scrollable.ensureVisible(t.element(finder), alignment: 0.5);
        await t.pumpAndSettle();
        await t.tap(finder);
        for (var k = 0; k < 100; k++) {
          await t.pump(const Duration(milliseconds: 100));
          if (find.text('正在核对伴侣权限').evaluate().isEmpty) break;
        }
        await t.pumpAndSettle();
      }

      await select('核对这张合影');
      expect(find.byType(RawImage), findsWidgets);
      await select('同意收录此项');
      await hit('预览月报');
      await hit('复制导出月报文字');
      final text = (await Clipboard.getData('text/plain'))!.text!;
      expect(text, contains(second.asset.substring(0, 8)));
      expect(text, isNot(contains(photo.asset.substring(0, 8))));
      expect(text, isNot(contains('虚构私密')));
      await hit('管理收录');
      await hit('取消收录');
      expect((await peer('export')).items, isEmpty);
      return;
    }
    final items = (await peer('list')).items;
    expect(items, hasLength(3));
    for (final item in items) {
      await peer('agree', item);
    }
    await start();
    await hit('家人');
    await hit('家庭管理');
    await hit('两人月报');
    await hit('上个月');
    expect(find.text('本月暂无可选内容'), findsOneWidget);
    await hit('下个月');
    await hit('预览月报');
    expect(find.text('本月还没有双方同意的内容'), findsOneWidget);
    await hit('管理收录');
    await hit('不收录');
    await hit('同意收录此项');
    await hit('同意收录此项');
    await hit('核对这张合影');
    final pictureWidget = t.widget<RawImage>(find.byType(RawImage).last);
    final pixels = (await pictureWidget.image!.toByteData())!;
    expect(pixels.getUint8(0), greaterThan(220));
    await hit('同意收录此项');
    await hit('预览月报');
    await hit('复制导出月报文字');
    Future<String> copied() async =>
        (await Clipboard.getData('text/plain'))!.text!;
    final first = await copied();
    expect(first, contains('心愿 1 · 问答 1 · 合影 1'));
    expect(first, contains(board.prompt));
    expect(first, contains('虚构踏青'));
    expect(first, contains(photo.asset.substring(0, 8)));
    expect(first, isNot(contains('我的秘密')));
    expect(first, isNot(contains('一起赏花')));
    final q = (await peer('list')).items
        .singleWhere((i) => i.source.contains('/question/'));
    await peer('cancel', q);
    await hit('复制导出月报文字');
    expect(find.textContaining('心愿 1 · 问答 0 · 合影 1'), findsOneWidget);
    await hit('复制导出月报文字');
    expect(await copied(), isNot(contains(board.prompt)));
    link.offline = true;
    await hit('刷新月报');
    expect(find.textContaining('虚构踏青'), findsNothing);
    link.offline = false;
    await hit('刷新月报');
    link.hold = Completer<void>();
    await t.ensureVisible(find.text('预览月报'));
    await t.pumpAndSettle();
    await t.tap(find.text('预览月报'));
    await t.pump();
    await link.arrived.future.timeout(const Duration(seconds: 5));
    await peer(
      'cancel',
      (await peer('list')).items
          .singleWhere((i) => i.source.contains('/wish/')),
    );
    link.hold!.complete();
    await t.pumpAndSettle();
    await hit('刷新月报');
    await hit('预览月报');
    expect(find.textContaining('虚构踏青'), findsNothing);
    await peer(
      'agree',
      (await peer('list')).items
          .singleWhere((i) => i.source.contains('/wish/')),
    );
  });
}

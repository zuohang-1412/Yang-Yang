import 'dart:convert';
import 'dart:io';

import 'package:yangyang/features/diary_store.dart' show clipChannel;

import 'artwork_test.dart' show fixture;

import 'package:uuid/uuid.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'accounts.dart';

class _Link extends Transport {
  bool offline = false;

  String downloaded = "";
  bool delay = false;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) {
      throw const ApiFailure('network');
    }
    final result = await super.send(method, path, body: body, token: token);
    if (body?['action'] == 'download') downloaded = result['image'] as String;
    if (delay && body?['action'] == 'view') {
      await Future<void>.delayed(const Duration(seconds: 5));
    }
    return result;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('相册协作、撤权与冷启', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);

    const number = int.fromEnvironment('YY_FIXTURE');
    expect(number, inInclusiveRange(1000, 9999));

    final link = _Link();
    addTearDown(link.close);
    final api = ApiClient(link);
    Future<void> hit(String label) async {
      debugPrint('点击 $label');
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle(
        const Duration(milliseconds: 50),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );

      final f = find.text(label);
      for (var i = 0; i < 240 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 50));
      }
      expect(f, findsWidgets, reason: label);
      await Scrollable.ensureVisible(t.element(f.last), alignment: 0.5);
      await t.pumpAndSettle(
        const Duration(milliseconds: 50),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
      final chip = find.widgetWithText(FilterChip, label);
      await t.tap(chip.evaluate().isEmpty ? f.last : chip.last);
      await t.pumpAndSettle(
        const Duration(milliseconds: 50),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
    }

    Future<void> see(String text) async {
      for (
        var i = 0;
        i < 200 && find.textContaining(text).evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 50));
      }
      expect(find.textContaining(text), findsWidgets, reason: text);
    }

    FlutterSecureStorage store(String name) => FlutterSecureStorage(
      aOptions: AndroidOptions(storageNamespace: name),
      iOptions: IOSOptions(
        accountName: name,
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );

    final me = IdentityRepository(api, store('albumMe$number'));
    final elder = IdentityRepository(api, store('albumPeer$number'));
    const cold = bool.fromEnvironment('READ_BACK');
    expect(Uri.parse(Transport.origin).host, '127.0.0.1');
    if (!cold) {
      final p = await testAccount(me, '139000${number}1', '青禾');
      final e = await testAccount(elder, '139000${number}2', '春兰');
      final png = base64Encode(await (await fixture())!.readAsBytes());
      await me.authenticated((a, token) async {
        final inv = await a.invitePartner(
          PartnerRequest(
            yangyangId: e.profile.yangyangId,
            requestId: const Uuid().v4(),
            intent: 'new_family',
          ),
          token,
        );
        await elder.authenticated(
          (api, t) => api.acceptPartner(
            InvitationAction(invitationId: inv.invitationId),
            t,
          ),
        );
        await a.writePrivateRecords(
          RecordChanges(
            importing: false,
            items: [
              for (final day in ["01", "02"])
                RecordUpdate(
                  kind: 'diary',
                  record: const Uuid().v4(),
                  version: 0,
                  payload: jsonEncode({
                    'author': p.profile.yangyangId,
                    'kind': '时光日记',
                    'subject': '自己',
                    'body': '不共享正文',
                    'time': '2026-02-${day}T12:00:00',
                    'photo': png,
                  }),
                ),
            ],
          ),
          token,
        );
      });
    }
    Future<void> open(IdentityRepository user) async {
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
      await t.pumpWidget(
        ProviderScope(
          overrides: [identityProvider.overrideWithValue(user)],
          child: const YangYangApp(),
        ),
      );
      await hit('家人');
      await hit('亲友空间');
      await see('收到的分享');
    }

    if (!cold) {
      await open(me);
      await hit('相册协作');
      await see('暂无协作相册');
      await open(elder);
      await hit('相册协作');
      await see('新建相册');
      await hit(t.widget<Text>(find.textContaining('新建相册')).data!);
      await see('我管理');
      for (final label in ['上传', '下载', '点赞', '评论']) {
        await hit(label);
        await see('我管理');
      }
      expect(
        t
            .widgetList<FilterChip>(find.byType(FilterChip))
            .where((c) => c.selected)
            .length,
        4,
      );
      await open(me);
      await hit('相册协作');
      await see('核对 2026');
      await hit('核对 2026-02-01 · 本人照片');
      await hit('确认上传到宝宝');
      await see('我的分享');
      await hit('赞 · 0');
      await see('取消赞 · 1');
      await t.enterText(find.byType(TextField).last, '春日');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await see('我 · 春日');
      await hit('查看照片');
      await see('我的分享');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final dir = await Directory.systemTemp.createTemp('collab');
      addTearDown(() => dir.delete(recursive: true));
      File? saved;
      bool kept = false;
      messenger.setMockMethodCallHandler(clipChannel, (call) async {
        if (call.method == 'pickStories') return true;
        if (call.method == 'writeStory') {
          saved = File('${dir.path}/${call.arguments["name"]}');
          await saved!.writeAsBytes(call.arguments["bytes"], flush: true);
        }
        if (call.method == 'finishStories') kept = call.arguments == true;
        return null;
      });
      try {
        await hit('下载预览');
        await see('已下载预览图');
        expect(kept, isTrue);
        expect(link.downloaded, isNotEmpty);
        expect(base64Encode(await saved!.readAsBytes()), link.downloaded);
      } finally {
        messenger.setMockMethodCallHandler(clipChannel, null);
      }
      await hit('核对 2026-02-02 · 本人照片');
      await hit('确认上传到宝宝');
      await see('我的分享');
      expect(find.text('我的分享'), findsNWidgets(2));
      link.offline = true;
      await hit('下载预览');
      await see('重新核对相册');
      link.offline = false;
      await hit('重新核对相册');
      await see('我的分享');
      return;
    }
    await open(elder);
    await hit('相册协作');
    await see('对方 · 春日');
    await hit('上传');
    await see('我管理');
    await hit('下载');
    await see('我管理');
    for (final label in ['上传', '下载']) {
      expect(
        t.widget<FilterChip>(find.widgetWithText(FilterChip, label)).selected,
        isFalse,
      );
    }
    await open(me);
    await hit('相册协作');
    await see('我的分享');
    expect(find.text('下载预览'), findsNothing);
    final family = await me.authenticated(
      (a, t) async => (await a.myFamilies(t)).items.single.familyId,
    );
    await hit('撤回我的分享');
    await see('我 · 春日');
    expect(find.text('我的分享'), findsOneWidget);
    await Scrollable.ensureVisible(
      t.element(find.text('查看照片')),
      alignment: 0.5,
    );
    await t.pumpAndSettle();
    link.delay = true;
    await t.tap(find.text('查看照片'));
    await t.pump(const Duration(milliseconds: 500));
    await elder.authenticated((a, t) async {
      final room = (await a.collaboration(
        AlbumAction(family: family, album: '宝宝'),
        t,
      )).rooms.single;
      await a.collaboration(
        AlbumAction(
          family: family,
          album: '宝宝',
          room: room.room,
          revision: room.revision,
          action: 'remove',
          entry: room.entries.single.entry,
        ),
        t,
      );
    });
    await see('重新核对相册');
    await hit('重新核对相册');
    await see('对方管理');
    expect(find.text('我的分享'), findsNothing);
    await open(elder);
    await hit('相册协作');
    await see('我管理');
    await hit('撤销协作并清空本册分享');
    await hit('确认撤销');
    await see('暂无协作相册');
    await open(me);
    await hit('相册协作');
    await see('暂无协作相册');
  });
}

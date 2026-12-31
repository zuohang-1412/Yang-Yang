import 'package:yangyang/features/object_cards.dart';

import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:record/record.dart';

import '../test/fixture_mic.dart';

import 'package:crypto/crypto.dart';

import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/yangyang_app.dart';

import 'care_route.dart';

import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'package:yangyang/features/object_book.dart';

class _Repo extends IdentityRepository {
  _Repo(super.api, super.vault);
  bool drop = false, offline = false;
  bool revoke = false, other = true;
  @override
  Future<List<LetterChild>> letterChildren(String owner, int revision) async {
    if (offline) throw const ApiFailure("network");
    final items = await super.letterChildren(owner, revision);
    if (items.isEmpty) return items;
    return [
      if (!revoke) ...items,
      if (other)
        (
          target: 'other/kid/grant',
          label: '虚构二家 · 云云',
          version: 1,
          storyRef: 'other',
        ),
    ];
  }

  @override
  Future<ObjectBook> objectBook(
    String owner,
    int revision,
    LetterChild child,
    bool Function() active, {
    Map<String, dynamic>? change,
  }) async {
    final result = await super.objectBook(
      owner,
      revision,
      child,
      active,
      change: change,
    );
    if (drop && change != null) {
      drop = false;
      throw const ApiFailure('network');
    }
    return result;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('实物认知卡观察与单次示范', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = Transport();
    addTearDown(link.close);

    const phase = int.fromEnvironment('PHASE');
    const first = phase == 1;
    const n = int.fromEnvironment('FIXTURE');

    final repo = _Repo(ApiClient(link), vault);
    ProviderContainer container() => ProviderContainer(
      overrides: [identityProvider.overrideWithValue(repo)],
    );
    final c = container();
    addTearDown(() => c.dispose());
    Future<void> hit(String label) async {
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
      await t.pump(const Duration(milliseconds: 400));
      final f = find.text(label);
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
      if (f.last.hitTestable().evaluate().isEmpty) {
        await Scrollable.ensureVisible(t.element(f.last), alignment: 0.25);
        await t.pumpAndSettle();
      }
      await t.tap(f.last.hitTestable());
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
    }

    Future<void> see(String text) async {
      for (
        var i = 0;
        i < 120 && find.textContaining(text).evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.textContaining(text), findsWidgets, reason: text);
    }

    Future<void> open() async {
      await t.pumpWidget(
        UncontrolledProviderScope(container: c, child: const YangYangApp()),
      );
      await see('家人');
      await hit('家人');
      await openGrantRoute(t);
      await see('临时照护');
    }

    final account = n;
    const key = 'card-test-session';
    Future<String> fingerprint() async => sha256
        .convert(
          (await vault.read(key: IdentityRepository.sessionKey))!.codeUnits,
        )
        .toString();
    if (first) {
      await repo.login('1390000$account', 'fictional-test-$account');
      await vault.write(key: key, value: await fingerprint());
    } else {
      expect(await fingerprint(), await vault.read(key: key));
    }

    await open();

    await hit('实物认知卡');
    final owner = (await repo.diaryOwner())!;
    final rev = IdentityRepository.sessionRevision.value;
    final kids = await repo.letterChildren(owner, rev);
    await see(kids.first.label);
    final panel = t.state<ObjectCardsState>(find.byType(ObjectCards));
    Future<bool?> attached(String id) =>
        const MethodChannel('yangyang/soothing')
            .invokeMethod<bool>('attached', {'id': id});

    Future<void> fill(int index, String value) async {
      final f = find.byType(TextField).at(index);
      await Scrollable.ensureVisible(t.element(f));
      await t.enterText(f, value);
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle();
    }

    if (first) {
      final original = RecordPlatform.instance;
      final mic = FixtureMic();
      RecordPlatform.instance = mic;
      addTearDown(() => RecordPlatform.instance = original);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('yangyang/reminders');
      bool allow = false;
      final canvas = ui.PictureRecorder();
      ui.Canvas(canvas).drawCircle(
        const ui.Offset(24, 24),
        20,
        ui.Paint()..color = const ui.Color(0xffff8800),
      );
      final picture = await canvas.endRecording().toImage(48, 48);
      final bytes = await picture.toByteData(format: ui.ImageByteFormat.png);
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => allow ? bytes!.buffer.asUint8List() : null,
      );
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await hit('拍照');
      await see('拍照不可用');
      await hit('录示范（最多 8 秒）');
      await see('录音不可用');
      await fill(0, '2024-02-29');
      await fill(1, '橘子');
      await hit('制作卡片');
      await see('橘子 ·');
      await hit('编辑卡片');
      await fill(2, '家乡话');
      allow = mic.allowed = true;
      await hit('拍照');
      await see('照片已就绪');
      await hit('录示范（最多 8 秒）');
      final pcm = Uint8List(44100 * 3);
      for (int i = 1; i < pcm.length; i += 2) {
        pcm[i] = (i ~/ 200).isEven ? 1 : 255;
      }
      mic.pcm.add(pcm);
      await hit('结束录音');
      await see('录音已就绪');
      await hit('保存修改');
      await see('橘子 · 家乡话');
      await hit('播放示范');
      await see('正在播放示范');
      final clock = Stopwatch()..start();
      await see('播放已结束');
      expect(clock.elapsedMilliseconds, inInclusiveRange(1200, 7500));
      expect(find.text('听过示范'), findsNothing);
      expect(find.textContaining('自己说出「'), findsNothing);
      await hit('编辑卡片');
      await fill(3, '桔桔');
      await hit('确认听过示范');
      await see('听过示范');
      expect(find.textContaining('自己说出「'), findsNothing);
      expect(panel.words.text, '桔桔');
      expect(panel.photo, isNotNull);
      expect(panel.audio, isNotNull);
      await hit('编辑卡片');
      await see('请先保存或放弃');
      await hit(kids[1].label);
      await see('再换孩子');
      expect(panel.child, kids.first);
      await hit('取消编辑');
      repo.drop = true;
      await hit('确认自己说出');
      await see('核对并重试');
      await hit('核对并重试');
      await see('自己说出「桔桔」');
      expect(find.text('自己说出「桔桔」'), findsOneWidget);
      await repo.authenticated(
        (api, t) => api.renameSelf(Nickname(nickname: '新署名'), t),
      );
      await hit('编辑卡片');
      await fill(1, '小橘子');
      await hit('保存修改');
      await see('小橘子 ·');
      await hit('录示范（最多 8 秒）');
      mic.pcm.add(pcm);
      repo.offline = true;
      await panel.load(check: true);
      await t.pumpAndSettle();
      expect(mic.recording, isFalse);
      expect(panel.audio, isNull);
      repo.offline = false;
      await hit('重新核对');
      await see('小橘子 ·');
    } else {
      await see('小橘子 ·');
      expect(find.byType(Image), findsWidgets);
      expect(find.textContaining('新署名'), findsNothing);
      await fill(0, '2024-03-01');
      await hit('只看这一天');
      expect(find.textContaining('桔桔'), findsNothing);
      await fill(0, '2024-02-29');
      await see('自己说出「桔桔」');
      await hit('播放示范');
      await see('正在播放示范');
      final id0 = panel.playing;
      expect(await attached(id0), isTrue);
      await hit(kids[1].label);
      await see('暂无卡片');
      expect(await attached(id0), isFalse);
      expect(find.text('停止播放'), findsNothing);
      await hit(kids.last.label);
      await see('暂无卡片');
      await hit(kids.first.label);
      await see('自己说出「桔桔」');
      await hit('确认听过示范');
      await see('新署名');
      await hit('删除这次观察');
      await see('已保存');
      await hit('播放示范');
      await see('正在播放示范');
      final id1 = panel.playing;
      expect(await attached(id1), isTrue);
      repo.revoke = true;
      await hit('确认听过示范');
      await see('家庭授权有变化');
      expect(await attached(id1), isFalse);
      expect(find.textContaining('桔桔'), findsNothing);
      repo.revoke = false;
      await hit('重新核对');
      await see('自己说出「桔桔」');
      await fill(0, '无效');
      await hit('播放示范');
      await see('正在播放示范');
      final id2 = panel.playing;
      expect(await attached(id2), isTrue);
      await hit('删除卡片');
      await hit('确认删除卡片和全部观察');
      await see('暂无卡片');
      expect(await attached(id2), isFalse);
      await fill(0, '2024-03-02');
      await fill(1, '茶杯');
      await hit('制作卡片');
      await see('茶杯 ·');
      await repo.signOut();
      await t.pumpAndSettle();
      await repo.login('1390000${n + 1}', 'fictional-test-${n + 1}');
      await t.pumpAndSettle();
      expect(find.textContaining('茶杯'), findsNothing);
      await expectLater(
        repo.objectBook(owner, rev, kids.first, () => true),
        throwsA(isA<ApiFailure>()),
      );
    }
    await t.pumpWidget(const SizedBox.shrink());
  });
}

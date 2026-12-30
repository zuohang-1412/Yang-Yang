import '../test/fixture_mic.dart';

import 'package:record/record.dart';

import 'accounts.dart';

import 'package:yangyang/features/soothing.dart';

import 'package:uuid/uuid.dart';

import 'package:yangyang/api/client.g.dart' hide Archive;
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'dart:typed_data';

import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Link extends Transport {
  final writes = <Map<String, dynamic>>[];
  bool revoked = false;

  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (revoked && path.endsWith('/sleep-current')) {
      throw const ApiFailure('forbidden');
    }
    if (path.endsWith('/sleep-start')) writes.add(body!);
    final result = await super.send(method, path, body: body, token: token);

    return result;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('安抚播放与实际入睡隔离', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = _Link();
    addTearDown(link.close);
    final asleep = DateTime.now().toUtc().subtract(const Duration(minutes: 1));
    var now = asleep.subtract(const Duration(minutes: 10));
    final c = ProviderContainer(
      overrides: [
        identityProvider.overrideWithValue(
          IdentityRepository(ApiClient(link), vault, sleepClock: () => now),
        ),
      ],
    );
    addTearDown(c.dispose);
    final repo = c.read(identityProvider);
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
      await t.ensureVisible(f.last);
      await t.pumpAndSettle();
      await t.tap(f.last);
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
    }

    Future<void> see(String text) async {
      for (
        var i = 0;
        i < 100 && find.textContaining(text).evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.textContaining(text), findsWidgets, reason: text);
    }

    const phone = String.fromEnvironment('PHONE');
    Future<void> open(String number) async {
      await testAccount(repo, number, '虚构小禾');
      await repo.authenticated((api, token) async {
        if ((await api.myGrowth(token)).items.isEmpty) {
          await api.confirmSoloChild(
            ConfirmedChild(
              requestId: const Uuid().v4(),
              nickname: '豆豆',
              parentRole: 'mother',
              guardianConsent: true,
            ),
            token,
          );
        }
      });
      await t.pumpWidget(
        UncontrolledProviderScope(container: c, child: const YangYangApp()),
      );
      await see('按人选择首页');
      await hit('常用记录');
      await see(' · 豆豆（');
      await hit(t.widget<Text>(find.textContaining(' · 豆豆（').first).data!);
    }

    Future<void> enter() async {
      await hit('记录入睡或醒来（按授权共享）');
      await see('安抚声音与计时');
    }

    Future<void> check(int n) async {
      expect(await SoothingState.channel.invokeMethod<int>('status'), n);
    }

    final original = RecordPlatform.instance;
    final mic = FixtureMic();
    RecordPlatform.instance = mic;
    addTearDown(() => RecordPlatform.instance = original);
    Future<void> fixture() async {
      mic.allowed = true;
      await hit('录制故事');
      final state = t.state<SoothingState>(find.byType(Soothing));
      expect(
        mic.recording,
        isTrue,
        reason: '${state.busy} ${state.note} ${state.foreground}',
      );
      expect(mic.last?.encoder, AudioEncoder.pcm16bits);
      expect(mic.last?.numChannels, 1);
      expect(mic.last?.sampleRate, 22050);
      await see('结束录音');
      final pcm = Uint8List(44100);
      for (int i = 1; i < pcm.length; i += 2) {
        pcm[i] = (i ~/ 200).isEven ? 1 : 255;
      }
      mic.pcm.add(pcm);
      await t.pump();
      await hit('结束录音');
      await see('故事已就绪');
    }

    await open(phone);
    await enter();
    await hit('播放本机白噪声');
    await check(1);
    await hit('停止播放');
    await hit('录制故事');
    await see('无法录音');
    await check(0);
    await fixture();
    await hit('混音播放');
    await check(2);
    await hit('暂停播放');
    final panel = t.state<SoothingState>(find.byType(Soothing));
    final session = {'id': panel.id};
    await SoothingState.channel.invokeMethod<int>('stop', session);
    await see('播放中断');
    expect(await SoothingState.channel.invokeMethod<int>('resume', session), 0);
    await check(0);
    await hit('10 秒');
    await hit('混音播放');
    await check(2);
    await hit('暂停播放');
    await check(0);
    await hit('继续播放');
    await check(2);
    await Future<void>.delayed(const Duration(seconds: 11));
    await check(0);
    await see('定时结束');
    expect(link.writes, isEmpty);
    await hit('仅播故事');
    await hit('播放故事');
    await check(1);
    panel.didChangeAppLifecycleState(AppLifecycleState.inactive);
    await t.pumpAndSettle();
    await check(0);
    expect(panel.story, isNull);
    await fixture();
    await hit('混音播放');
    await check(2);
    link.revoked = true;
    await t.pump(const Duration(seconds: 6));
    await t.pumpAndSettle();
    await check(0);
    expect(find.byType(Soothing), findsNothing);
    link.revoked = false;
    await enter();
    await fixture();
    await hit('混音播放');
    await check(2);
    await repo.signOut();
    await t.pumpAndSettle();
    await check(0);
    await t.pumpWidget(const SizedBox.shrink());
    await open('${phone.substring(0, 10)}9');
    await enter();
    expect(find.text('删除故事'), findsNothing);
    await hit('播放本机白噪声');
    await check(1);
    expect(link.writes, isEmpty);
    now = asleep;
    await hit('确认现在入睡');
    await see('睡眠中');
    await check(0);
    expect(
      link.writes.single.keys,
      unorderedEquals(['target', 'occurred', 'requestId']),
    );
    expect(DateTime.parse(link.writes.single['occurred'] as String), asleep);
    await t.pumpWidget(const SizedBox.shrink());
    // Check the native deadline without any widget or Dart countdown running.
    expect(
      await SoothingState.channel.invokeMethod<int>('play', {
        'id': 'deadline',
        'seconds': 2,
        'tracks': [whiteNoise().buffer.asUint8List()],
      }),
      1,
    );
    await Future<void>.delayed(const Duration(seconds: 3));
    await check(0);
    expect(
      await SoothingState.channel.invokeMethod<bool>('attached', {
        'id': 'deadline',
      }),
      false,
    );
  });
}

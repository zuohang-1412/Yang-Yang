import 'fixture_mic.dart';

import 'package:record/record.dart';

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/soothing.dart';

void main() {
  testWidgets('拒绝录音后再授权，结束录音和删除', (t) async {
    final original = RecordPlatform.instance;
    final mic = FixtureMic();
    RecordPlatform.instance = mic;
    addTearDown(() => RecordPlatform.instance = original);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpWidget(const MaterialApp(home: Scaffold(body: Soothing())));
    await t.tap(find.text('录制故事'));
    await t.pumpAndSettle();
    expect(find.textContaining('无法录音'), findsOneWidget);
    mic.allowed = true;
    await t.tap(find.text('录制故事'));
    await t.pumpAndSettle();
    expect(mic.recording, isTrue);
    mic.pcm.add(Uint8List(44100));
    await t.pump();
    await t.tap(find.text('结束录音'));
    await t.pumpAndSettle();
    await t.tap(find.text('删除故事'));
    await t.pumpAndSettle();
    expect(find.text('录制故事'), findsOneWidget);
  });
  test('白噪声为低幅非静音单声道 PCM，长度与头一致', () {
    final wav = whiteNoise();
    expect(wav.getUint32(24, Endian.little), 22050);
    expect(wav.getUint32(40, Endian.little), wav.lengthInBytes - 44);
    final samples = [
      for (int i = 44; i < wav.lengthInBytes; i += 2)
        wav.getInt16(i, Endian.little),
    ];
    expect(samples.toSet().length, greaterThan(1000));
    expect(samples.every((s) => s.abs() <= 2048), isTrue);
  });
  testWidgets('原生失败时可重试，失焦清除故事并拒绝迟到回调', (t) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final reply = Completer<int>();
    final calls = <String>[];
    messenger.setMockMethodCallHandler(SoothingState.channel, (call) async {
      calls.add(call.method);
      if (calls.length == 1) throw PlatformException(code: 'failed');
      if (call.method == 'play') return reply.future;
      return 0;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SoothingState.channel, null),
    );
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpWidget(const MaterialApp(home: Scaffold(body: Soothing())));
    await t.tap(find.text('播放本机白噪声'));
    await t.pumpAndSettle();
    expect(find.textContaining('播放失败'), findsOneWidget);
    final panel = t.state<SoothingState>(find.byType(Soothing));
    panel.acceptPcm(Uint8List(22050));
    await t.pump();
    await t.tap(find.text('混音播放'));
    await t.pump();
    panel.didChangeAppLifecycleState(AppLifecycleState.inactive);
    reply.complete(2);
    await t.pumpAndSettle();
    expect(calls, ['play', 'stop', 'play', 'stop']);
    expect(panel.story, isNull);
    expect(find.text('录制故事'), findsOneWidget);
    expect(find.text('继续播放'), findsNothing);
  });
}

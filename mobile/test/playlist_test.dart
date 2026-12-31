import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:material_ui/material_ui.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/playlist.dart';

class _Owner extends Fake implements IdentityRepository {
  @override
  Future<String?> diaryOwner() async => 'A';
}

void main() {
  testWidgets('中途断流不进下一首、不重置原书签，失权清除编辑弹窗', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    final before = VideoPlayerPlatform.instance;
    final fake = _Player();
    VideoPlayerPlatform.instance = fake;
    addTearDown(() => VideoPlayerPlatform.instance = before);
    await tester.pumpWidget(MaterialApp(home: Playlist(_Owner(), 'A')));
    await tester.pumpAndSettle();
    final state = tester.state<PlaylistState>(find.byType(Playlist));
    final a = Track('山', '甲', 1, 'https://example.org/a')
      ..second = 4
      ..note = '白云';
    final b = Track('山', '乙', 2, 'https://example.org/b');
    state.fields.first.text = '草稿';
    state.receive(Uint8List(4410));
    await state.save([a, b]);
    expect(state.recording, isNotNull);
    expect(state.fields.first.text, '草稿');
    final run = state.start(state.tracks, resume: true);
    await tester.pump();
    expect(fake.playing, true);
    expect(fake.position.inSeconds, 4);
    fake.events.addError(
      PlatformException(code: 'offline', message: 'offline'),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await run;
    expect(fake.created, 1);
    expect(fake.disposed, true);
    expect(a.second, 4);
    expect(a.note, '白云');
    expect(state.current, isNull);
    unawaited(state.edit(a, '保存'));
    await tester.pumpAndSettle();
    expect(find.text('白云'), findsWidgets);
    IdentityRepository.receiptScope.value++;
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('白云'), findsNothing);
  });

  test('只接受获准直链，拒绝本机文件和带身份的地址', () {
    for (final url in [
      'http://example.org/a',
      'file:///a',
      'https://u:p@example.org/a',
      'https:///a',
      'https://example.org/a#t=4',
    ]) {
      expect(validSource(url), false);
    }
    expect(validSource('https://example.org/a.mp3'), true);
  });
  test('换链保留本版书签，年龄筛选不改变顺序', () {
    final a = Track('山', '甲', 3, 'https://example.org/a')
      ..second = 23
      ..note = '云';
    final b = Track('山', '乙', 5, null);
    final c = Track.from(a.json())..link = 'https://example.org/b';
    expect([c.second, c.note, c.version], [23, '云', '甲']);
    expect([b.second, b.note], [0, '']);
    expect(queue([b, c], 4), [c]);
    expect(queue([b, c], 5), [b, c]);
  });
}

class _Player extends VideoPlayerPlatform {
  late final events = StreamController<VideoEvent>(onCancel: () async {});
  int created = 0;
  bool playing = false;
  bool loading = false;
  double volume = 1;
  bool disposed = false;
  Duration position = Duration.zero;

  @override
  Future<void> init() async {}
  @override
  Future<int> createWithOptions(VideoCreationOptions options) async {
    created++;
    if (loading) return 1;
    events.add(
      VideoEvent(
        eventType: VideoEventType.initialized,
        duration: const Duration(milliseconds: 4600),
        size: const Size(1080, 1920),
      ),
    );
    return 1;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => events.stream;
  @override
  Future<void> dispose(int playerId) async {
    disposed = true;
    unawaited(events.close());
  }

  @override
  Future<void> setLooping(int playerId, bool looping) async {}
  @override
  Future<void> setVolume(int playerId, double volume) async =>
      this.volume = volume;
  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}
  @override
  Future<void> play(int playerId) async => playing = true;
  @override
  Future<void> pause(int playerId) async => playing = false;
  @override
  Future<Duration> getPosition(int playerId) async => position;
  @override
  Future<void> seekTo(int playerId, Duration target) async => position = target;
  @override
  Widget buildViewWithOptions(VideoViewOptions options) =>
      const SizedBox.expand();
}

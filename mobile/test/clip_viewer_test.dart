import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';
import 'package:yangyang/features/clip_viewer.dart';
import 'package:yangyang/features/diary_store.dart';

void main() {
  late _Player player;
  late BuildContext context;
  final url = Uri.parse('http://127.0.0.1/example.mp4');
  Future<void> home(WidgetTester t) async {
    final before = VideoPlayerPlatform.instance;
    player = _Player();
    VideoPlayerPlatform.instance = player;
    addTearDown(() => VideoPlayerPlatform.instance = before);
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (ctx) {
            context = ctx;
            return const Text('相册');
          },
        ),
      ),
    );
  }

  testWidgets('全屏播放、暂停后拖动、续播、播完重播、关闭释放', (t) async {
    await home(t);
    final done = videoViewer(context, url, () => true, false, () async => true);
    await t.pumpAndSettle();
    expect(find.byType(VideoPlayer), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    if (!serverRecordsEnabled) {
      await t.tap(find.text('播放'));
      await t.pump();
    }
    expect(player.playing, isTrue);
    await t.tap(find.text('暂停'));
    await t.pump();
    expect(player.playing, isFalse);
    await t.tap(find.byType(Slider));
    await t.pumpAndSettle();
    expect(player.position.inMilliseconds, closeTo(5000, 200));
    expect(player.playing, isFalse);
    await t.tap(find.text('播放'));
    await t.pump();
    expect(player.playing, isTrue);
    await t.drag(find.byType(Slider), const Offset(80, 0));
    await t.pumpAndSettle();
    expect(player.position.inMilliseconds, greaterThan(5000));
    expect(player.playing, isTrue);
    player.events.add(VideoEvent(eventType: VideoEventType.completed));
    await t.pumpAndSettle();
    expect(player.playing, isFalse);
    await t.tap(find.text('重播'));
    await t.pump();
    expect(player.position, Duration.zero);
    expect(player.playing, isTrue);
    closeSharedClip();
    await t.pump();
    expect(player.playing, isTrue);
    await t.tap(find.text('关闭'));
    await t.pumpAndSettle();
    await done;
    expect(player.playing, isFalse);
    expect(player.disposed, isTrue);
    expect(find.text('相册'), findsOneWidget);
  });

  testWidgets('切到后台立即移除视频，恢复前台不自动续播', (t) async {
    await home(t);
    final done = videoViewer(context, url, () => true, false, () async => true);
    await t.pumpAndSettle();
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    await done;
    expect(find.byType(VideoPlayer), findsNothing);
    expect(player.disposed, isTrue);
    expect(player.playing, isFalse);
  });

  testWidgets('等待授权期间切换账号不会展示、播放或继续等待', (t) async {
    await home(t);
    final auth = Completer<bool>();
    var active = true;
    final done = videoViewer(
      context,
      url,
      () => active,
      false,
      () => auth.future,
    );
    await t.pump();
    expect(find.byType(VideoPlayer), findsNothing);
    active = false;
    await t.pump(const Duration(milliseconds: 150));
    await t.pumpAndSettle();
    await done;
    auth.complete(true);
    await t.pump();
    expect(player.disposed, isTrue);
    expect(player.playing, isFalse);
  });

  testWidgets('保存时只静音解码，确认进度后释放，不显示播放器', (t) async {
    await home(t);
    final done = videoViewer(context, url, () => true, true, () async => true);
    await t.pump();
    expect(player.playing, isTrue);
    expect(player.volume, 0);
    expect(find.byType(VideoPlayer), findsNothing);
    player.position = const Duration(milliseconds: 100);
    await t.pump(const Duration(milliseconds: 300));
    await done;
    expect(player.playing, isFalse);
    expect(player.disposed, isTrue);
  });

  for (final loading in [true, false]) {
    testWidgets('共享原片${loading ? '加载' : '播放'}中撤销会主动关闭', (t) async {
      await home(t);
      player.loading = loading;
      late Future<void> done;
      await t.runAsync(() async {
        done = showSharedClip(context, Uint8List(20));
        await player.created.future.timeout(const Duration(seconds: 3));
        await Future<void>.delayed(Duration.zero);
      });
      await t.pump();
      expect(player.playing, !loading);
      closeSharedClip();
      await t.pumpAndSettle();
      await t.runAsync(() => done.timeout(const Duration(seconds: 3)));
      expect(find.byType(VideoPlayer), findsNothing);
      expect(player.playing, isFalse);
      expect(player.disposed, isTrue);
    });
  }
}

class _Player extends VideoPlayerPlatform {
  late final events = StreamController<VideoEvent>(onCancel: () async {});
  late final created = Completer<void>();
  bool playing = false;
  bool loading = false;
  double volume = 1;
  bool disposed = false;
  Duration position = Duration.zero;

  @override
  Future<void> init() async {}
  @override
  Future<int> createWithOptions(VideoCreationOptions options) async {
    created.complete();
    if (loading) return 1;
    events.add(
      VideoEvent(
        eventType: VideoEventType.initialized,
        duration: const Duration(seconds: 10),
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

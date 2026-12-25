import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

import 'diary_store.dart' show serveSharedClip, serverRecordsEnabled;

ValueNotifier<bool>? _sharedRevoked;

void closeSharedClip() => _sharedRevoked?.value = true;

Future<void> showSharedClip(
  BuildContext context,
  Uint8List bytes, {
  bool Function()? active,
  VoidCallback? saveToAlbum,
}) async {
  closeSharedClip();
  final revoked = _sharedRevoked = ValueNotifier(false);
  bool here() => !revoked.value && context.mounted && (active?.call() ?? true);
  try {
    if (!here()) return;
    await serveSharedClip(bytes, here, (url) async {
      if (!context.mounted || !here()) return;
      await videoViewer(
        context,
        url,
        here,
        false,
        () async => here(),
        revoked: revoked,
        saveToAlbum: saveToAlbum,
      );
    });
  } catch (_) {
    if (here()) rethrow;
  } finally {
    if (identical(_sharedRevoked, revoked)) _sharedRevoked = null;
    revoked.dispose();
  }
}

/// Use the same player for an encrypted local story, the picker handle and a
/// received clip. Only an explicit save or download requests a silent probe.
Future<void> videoViewer(
  BuildContext context,
  Uri url,
  bool Function() here,
  bool probe,
  Future<bool> Function() authorized, {
  ValueNotifier<bool>? revoked,
  VoidCallback? saveToAlbum,
}) async {
  if (!context.mounted || !here()) {
    if (probe) throw StateError('session');
    return;
  }
  final controller = VideoPlayerController.networkUrl(url);
  final ready = ValueNotifier(false);
  final stopped = Completer<void>();
  PageRoute<void>? route;
  bool valid() => !stopped.isCompleted && context.mounted && here();
  void stop() {
    if (stopped.isCompleted) return;
    stopped.complete();
    final page = route;
    if (page != null && page.isActive) page.navigator?.removeRoute(page);
  }

  final lifecycle = AppLifecycleListener(onInactive: stop);
  final watch = Timer.periodic(const Duration(milliseconds: 100), (_) {
    if (!valid()) stop();
  });
  revoked?.addListener(stop);
  try {
    if (!probe) {
      final page = route = PageRouteBuilder<void>(
        fullscreenDialog: true,
        transitionDuration: const Duration(milliseconds: 150),
        reverseTransitionDuration: const Duration(milliseconds: 120),
        pageBuilder: (_, _, _) => _ClipPage(
          controller: controller,
          saveToAlbum: saveToAlbum,
          ready: ready,
          active: () => valid() && route?.isCurrent == true,
        ),
        transitionsBuilder: (_, animation, _, child) =>
            FadeTransition(opacity: animation, child: child),
      );
      unawaited(
        Navigator.of(context, rootNavigator: true).push(page).then((_) {
          if (!stopped.isCompleted) stopped.complete();
        }),
      );
    }

    // Dismissal or revocation must also interrupt a slow decoder or auth check.
    await Future.any([controller.initialize(), stopped.future])
        .timeout(const Duration(seconds: 15));
    if (!valid()) {
      if (probe) throw StateError('session');
      return;
    }
    if (controller.value.size.isEmpty ||
        controller.value.duration <= Duration.zero) {
      throw StateError('format');
    }
    final allowed = await Future.any([
      authorized(),
      stopped.future.then((_) => false),
    ]);
    if (!valid()) {
      if (probe) throw StateError('session');
      return;
    }
    if (!allowed) throw StateError('session');
    if (probe) {
      await controller.setVolume(0);
      if (!valid()) throw StateError('session');
      await controller.play();
      for (var i = 0; i < 50; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        if (!valid() || controller.value.hasError) throw StateError('video');
        if (controller.value.position > Duration.zero) return;
      }
      throw StateError('decode');
    }
    if (route?.isCurrent != true) return;
    ready.value = true;
    if (serverRecordsEnabled || revoked != null) await controller.play();
    await stopped.future;
    if (controller.value.hasError) throw StateError('video');
  } finally {
    watch.cancel();
    lifecycle.dispose();
    revoked?.removeListener(stop);
    stop();
    try {
      if (controller.value.isInitialized) await controller.pause();
      await route?.completed;
    } finally {
      ready.dispose();
      await controller.dispose();
    }
  }
}

class _ClipPage extends StatefulWidget {
  const _ClipPage({
    required this.controller,
    required this.saveToAlbum,
    required this.ready,
    required this.active,
  });

  final VideoPlayerController controller;
  final VoidCallback? saveToAlbum;
  final ValueNotifier<bool> ready;
  final bool Function() active;

  @override
  State<_ClipPage> createState() => _ClipPageState();
}

class _ClipPageState extends State<_ClipPage> {
  VideoPlayerController get controller => widget.controller;
  double? _preview;
  bool? _resumeAfterSeek;
  bool _updating = false;
  bool _failed = false;

  Future<void> _change({Duration? seek}) async {
    if (_updating || !widget.active()) return;
    setState(() => _updating = true);
    try {
      final value = controller.value;
      if (value.isPlaying) await controller.pause();
      if (!mounted || !widget.active()) return;
      if (seek != null) {
        await controller.seekTo(seek);
        if (!(_resumeAfterSeek ?? value.isPlaying) || seek >= value.duration) {
          return;
        }
      } else if (value.isPlaying) {
        return;
      } else if (value.isCompleted) {
        await controller.seekTo(Duration.zero);
      }
      if (mounted && widget.active()) await controller.play();
    } catch (_) {
      _failed = true;
    } finally {
      if (mounted) {
        setState(() {
          _updating = false;
          _preview = null;
          _resumeAfterSeek = null;
        });
      }
    }
  }

  String _clock(Duration time) =>
      '${time.inMinutes}:${(time.inSeconds % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.black,
    body: Stack(
      fit: StackFit.expand,
      children: [
        ValueListenableBuilder(
          valueListenable: widget.ready,
          builder: (_, ready, _) {
            if (!ready) {
              return const Center(
                child: CircularProgressIndicator(color: Colors.white),
              );
            }
            return ValueListenableBuilder(
              valueListenable: controller,
              builder: (_, value, _) => _player(value),
            );
          },
        ),
        if (widget.saveToAlbum != null)
          SafeArea(
            minimum: const EdgeInsets.all(8),
            child: Align(
              alignment: Alignment.topRight,
              child: TextButton.icon(
                style: TextButton.styleFrom(
                  foregroundColor: Colors.white,
                  backgroundColor: Colors.black54,
                ),
                onPressed: widget.saveToAlbum,
                icon: const Icon(Icons.download_rounded),
                label: const Text('存到相册'),
              ),
            ),
          ),
        SafeArea(
          minimum: const EdgeInsets.all(8),
          child: Align(
            alignment: Alignment.topLeft,
            child: TextButton.icon(
              style: TextButton.styleFrom(
                foregroundColor: Colors.white,
                backgroundColor: Colors.black54,
              ),
              onPressed: () => Navigator.pop(context),
              icon: const Icon(Icons.close_rounded),
              label: const Text('关闭'),
            ),
          ),
        ),
      ],
    ),
  );

  Widget _player(VideoPlayerValue value) {
    if (_failed || value.hasError || value.duration <= Duration.zero) {
      return const Center(
        child: Text('视频无法播放，请关闭后重试', style: TextStyle(color: Colors.white)),
      );
    }
    final end = value.duration.inMicroseconds.toDouble();
    final position =
        _preview ?? value.position.inMicroseconds.clamp(0, end).toDouble();
    final label = value.isPlaying
        ? '暂停'
        : value.isCompleted
        ? '重播'
        : '播放';
    final icon = value.isPlaying
        ? Icons.pause_rounded
        : value.isCompleted
        ? Icons.replay_rounded
        : Icons.play_arrow_rounded;
    return Stack(
      fit: StackFit.expand,
      children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          onTap: _change,
          child: Center(
            child: AspectRatio(
              aspectRatio: value.aspectRatio,
              child: VideoPlayer(controller),
            ),
          ),
        ),
        if (!value.isPlaying || value.isBuffering)
          IgnorePointer(
            child: Center(
              child: value.isBuffering && value.isPlaying
                  ? const CircularProgressIndicator(color: Colors.white)
                  : CircleAvatar(
                      backgroundColor: Colors.black54,
                      foregroundColor: Colors.white,
                      radius: 34,
                      child: Icon(icon, size: 44),
                    ),
            ),
          ),
        Align(
          alignment: Alignment.bottomCenter,
          child: DecoratedBox(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Colors.transparent, Colors.black87],
              ),
            ),
            child: SafeArea(
              top: false,
              minimum: const EdgeInsets.fromLTRB(8, 16, 8, 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Slider(
                    activeColor: Colors.white,
                    inactiveColor: Colors.white38,
                    value: position,
                    max: end,
                    semanticFormatterCallback: (x) =>
                        _clock(Duration(microseconds: x.round())),
                    onChangeStart: (_) => _resumeAfterSeek = value.isPlaying,
                    onChanged: _updating
                        ? null
                        : (x) => setState(() => _preview = x),
                    onChangeEnd: (x) =>
                        _change(seek: Duration(microseconds: x.round())),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Row(
                      children: [
                        TextButton.icon(
                          style: TextButton.styleFrom(
                            foregroundColor: Colors.white,
                          ),
                          onPressed: _change,
                          icon: Icon(icon, size: 28),
                          label: Text(label),
                        ),
                        const Spacer(),
                        Flexible(
                          flex: 4,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              '${_clock(Duration(microseconds: position.round()))} / ${_clock(value.duration)}',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 15,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

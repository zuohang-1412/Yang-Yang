import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:record/record.dart';
import 'package:uuid/uuid.dart';

ByteData wave(Uint8List pcm) {
  final data = ByteData(44 + pcm.length);
  final bytes = data.buffer.asUint8List();
  bytes.setAll(0, 'RIFF'.codeUnits);
  bytes.setAll(8, 'WAVEfmt '.codeUnits);
  bytes.setAll(36, 'data'.codeUnits);
  for (final e in {
    4: 36 + pcm.length,
    16: 16,
    24: 22050,
    28: 44100,
    40: pcm.length,
  }.entries) {
    data.setUint32(e.key, e.value, Endian.little);
  }
  for (final e in {20: 1, 22: 1, 32: 2, 34: 16}.entries) {
    data.setUint16(e.key, e.value, Endian.little);
  }
  bytes.setAll(44, pcm);
  return data;
}

ByteData whiteNoise() {
  final rng = Random();
  final raw = ByteData(44100 * 3);
  for (int i = 0; i < raw.lengthInBytes; i += 2) {
    raw.setInt16(i, rng.nextInt(4096) - 2048, Endian.little);
  }
  return wave(raw.buffer.asUint8List());
}

class Soothing extends StatefulWidget {
  const Soothing({super.key});
  @override
  SoothingState createState() => SoothingState();
}

class SoothingState extends State<Soothing>
    with WidgetsBindingObserver, AutomaticKeepAliveClientMixin {
  static const channel = MethodChannel('yangyang/soothing');
  @override
  bool get wantKeepAlive => true;
  String id = '', note = '';
  int seconds = 600, count = 0;
  bool paused = false, noise = true, busy = false;
  Uint8List? story;
  AudioRecorder? recorder;
  Timer? poll, limit;
  final clock = Stopwatch();
  int epoch = 0;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    clear();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      clear();
      setState(() => note = '已中断，原声已清除。若刚允许麦克风，请再点录制故事。');
    }
  }

  void clear() {
    epoch++;
    busy = false;
    limit?.cancel();
    final old = recorder;
    recorder = null;
    if (old != null) unawaited(old.dispose().catchError((_) {}));
    story = null;
    noise = true;
    stop();
  }

  void stop() {
    poll?.cancel();
    clock.stop();
    if (id.isNotEmpty) {
      unawaited(
        channel.invokeMethod<int>('stop', {'id': id}).catchError((_) => 0),
      );
    }
    id = '';
    paused = false;
    count = 0;
  }

  @visibleForTesting
  void acceptPcm(Uint8List pcm) {
    if (pcm.length < 4410 || pcm.length.isOdd) throw const FormatException();
    setState(() {
      story = wave(pcm).buffer.asUint8List();
      note = '故事已就绪';
    });
  }

  bool get foreground =>
      mounted &&
      (ModalRoute.of(context)?.isCurrent ?? false) &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  Future<void> record() async {
    if (!foreground || busy) return;
    final ticket = ++epoch;
    setState(() {
      busy = true;
      note = '';
    });
    try {
      final mic = AudioRecorder();
      recorder = mic;
      if (!await mic.hasPermission()) throw StateError('permission');
      if (ticket != epoch) return;
      final stream = await mic.startStream(
        const RecordConfig(
          encoder: AudioEncoder.pcm16bits,
          sampleRate: 22050,
          numChannels: 1,
        ),
      );
      if (ticket != epoch) return;
      final data = BytesBuilder();
      final done = Completer<void>();
      stream.listen(
        (chunk) {
          if (ticket == epoch && data.length + chunk.length <= 44100 * 60) {
            data.add(chunk);
          }
        },
        onDone: () => done.complete(),
        onError: (Object e) => done.completeError(e),
        cancelOnError: true,
      );
      setState(() => busy = false);
      limit = Timer(const Duration(minutes: 1), finish);
      await done.future.timeout(const Duration(seconds: 65));
      if (ticket == epoch) acceptPcm(data.takeBytes());
    } catch (_) {
      if (ticket == epoch) note = '无法录音，请检查麦克风权限或重录';
    } finally {
      if (ticket == epoch) {
        limit?.cancel();
        final old = recorder;
        recorder = null;
        setState(() => busy = false);
        await old?.dispose().catchError((_) {});
      }
    }
  }

  Future<void> finish() async {
    setState(() => busy = true);
    final ticket = epoch;
    try {
      await recorder?.stop();
    } catch (_) {
      if (ticket == epoch) {
        clear();
        setState(() => note = '录音中断，请重录');
      }
    }
  }

  Future<void> command(String op) async {
    if (!foreground || busy) return;
    final ticket = ++epoch;
    setState(() => busy = true);
    try {
      if (op == 'play') {
        id = const Uuid().v4();
        count = (noise ? 1 : 0) + (story == null ? 0 : 1);
        clock
          ..reset()
          ..start();
      }
      final actual = await channel.invokeMethod<int>(op, {
        'id': id,
        if (op == 'play') ...{
          'seconds': seconds,
          'tracks': [?story, if (noise) whiteNoise().buffer.asUint8List()],
        },
      });
      if (ticket != epoch) return;
      paused = op == 'pause';
      if (actual != (paused ? 0 : count)) throw StateError('player');
      note = '';
      if (op == 'play') {
        poll = Timer.periodic(const Duration(milliseconds: 500), (_) async {
          if (busy) return;
          final before = epoch;
          final active = await channel
              .invokeMethod<int>('status')
              .catchError((_) => 0);
          final attached =
              !paused ||
              await channel
                      .invokeMethod<bool>('attached', {'id': id})
                      .catchError((_) => false) ==
                  true;
          if (before != epoch || busy || id.isEmpty) return;
          if (clock.elapsed.inSeconds >= seconds ||
              (!attached || active != (paused ? 0 : count))) {
            note = clock.elapsed.inSeconds >= seconds ? '定时结束' : '播放中断';
            stop();
          }
          setState(() {});
        });
      }
    } catch (_) {
      if (ticket == epoch) {
        stop();
        note = '播放失败，请检查声音设备后重试';
      }
    } finally {
      if (ticket == epoch) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('安抚声音与计时'),
        const Text('播放不计睡眠。实际睡着时再确认入睡。仅录获准的家人故事，最长一分钟，离页清除，不共享。'),
        if (note.isNotEmpty) Text(note),
        if (busy)
          const Text('处理中…')
        else if (recorder != null)
          TextButton(onPressed: finish, child: const Text('结束录音'))
        else if (id.isEmpty) ...[
          Wrap(
            children: [
              if (story == null)
                TextButton(onPressed: record, child: const Text('录制故事'))
              else
                TextButton(
                  onPressed: () => setState(() {
                    clear();
                    note = '已删除';
                  }),
                  child: const Text('删除故事'),
                ),
              if (story != null)
                TextButton(
                  onPressed: () => setState(() => noise = !noise),
                  child: Text(noise ? '仅播故事' : '混入白噪声'),
                ),
            ],
          ),
          const Text('定时关闭（暂停仍计时）'),
          Wrap(
            children: [
              for (final n in [10, 300, 600, 1200])
                TextButton(
                  onPressed: () => setState(() => seconds = n),
                  child: Text(
                    '${seconds == n ? "✓ " : ""}${n == 10 ? "10 秒" : "${n ~/ 60} 分钟"}',
                  ),
                ),
            ],
          ),
          FilledButton(
            onPressed: () => command('play'),
            child: Text(
              story == null
                  ? '播放本机白噪声'
                  : noise
                  ? '混音播放'
                  : '播放故事',
            ),
          ),
        ] else ...[
          Text(
            '${paused ? "已暂停" : "播放中"} · 剩余 ${max(0, seconds - clock.elapsed.inSeconds)} 秒',
          ),
          Wrap(
            children: [
              TextButton(
                onPressed: () => command(paused ? 'resume' : 'pause'),
                child: Text(paused ? '继续播放' : '暂停播放'),
              ),
              TextButton(
                onPressed: () => setState(() {
                  stop();
                  note = '已停止';
                }),
                child: const Text('停止播放'),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

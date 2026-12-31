import 'child_mode.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:video_player/video_player.dart';

import 'bookshelf.dart' show shelfPosition;
import 'identity/data/identity_repository.dart';
import 'soothing.dart' show wave;

Future<Directory> _root() async =>
    Directory('${(await getTemporaryDirectory()).path}/yangyang-playlist');
final playlistRecovery = _recover();
Future<void> _recover() async {
  try {
    final root = await _root();
    if (await root.exists()) await root.delete(recursive: true);
  } catch (_) {
    /* The platform may already have purged the cache. */
  }
}

bool validSource(String value) {
  final u = Uri.tryParse(value);
  return u != null &&
      u.host.isNotEmpty &&
      u.userInfo.isEmpty &&
      !u.hasFragment &&
      (u.scheme == 'https' ||
          (kDebugMode && u.scheme == 'http' && u.host == '127.0.0.1'));
}

class Track {
  Track(this.title, this.version, this.age, this.link, {this.audio});
  final String title, version;
  final int age;
  final String? audio;
  String? link;
  int second = 0;
  String note = '';
  Map<String, dynamic> json() => {
    'title': title,
    'version': version,
    'age': age,
    'link': link,
    'audio': audio,
    'second': second,
    'note': note,
  };
  factory Track.from(Map<String, dynamic> m) {
    final t =
        Track(m['title'], m['version'], m['age'], m['link'], audio: m['audio'])
          ..second = m['second']
          ..note = m['note'];
    if (t.age < 0 ||
        t.age > 18 ||
        t.second < 0 ||
        (t.link == null) == (t.audio == null) ||
        t.link != null && !validSource(t.link!)) {
      throw const FormatException();
    }
    return t;
  }
}

List<Track> queue(List<Track> all, int age) =>
    all.where((t) => t.age <= age).toList();

void openPlaylist(BuildContext context, IdentityRepository repo, String owner) {
  Navigator.push(
    context,
    MaterialPageRoute<void>(builder: (_) => Playlist(repo, owner)),
  );
}

class Playlist extends StatefulWidget {
  const Playlist(this.repo, this.owner, {super.key});
  final IdentityRepository repo;
  final String owner;
  @override
  State<Playlist> createState() => PlaylistState();
}

class PlaylistState extends State<Playlist> with WidgetsBindingObserver {
  static const store = FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.unlocked_this_device,
    ),
  );
  String get key => '${IdentityRepository.sessionKey}.playlist.${widget.owner}';
  final fields = List.generate(4, (_) => TextEditingController());
  List<Track> tracks = [];
  String status = '正在核对本机身份';
  bool allowed = false, busy = true, rights = false;
  int age = 18, limit = 0, epoch = 0;
  double speed = 1;
  Timer? timer, cap;
  VideoPlayerController? player;
  Track? current;
  AudioRecorder? mic;
  String? recording;
  Directory? scratch;
  bool live(int id) => mounted && allowed && epoch == id;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(lock);
    IdentityRepository.receiptScope.addListener(lock);
    load();
  }

  Future<void> load() async {
    final id = epoch;
    try {
      if (await widget.repo.diaryOwner() != widget.owner) {
        throw StateError('owner');
      }
      final raw = await store.read(key: key);
      final list = [for (final m in jsonDecode(raw ?? '[]')) Track.from(m)];
      if (!mounted || id != epoch) return;
      setState(() {
        tracks = list;
        allowed = true;
        busy = false;
        status = '按添加顺序播放';
      });
    } catch (_) {
      if (mounted) lock();
    }
  }

  Route<void>? dialog;
  void lock() {
    if (dialog?.isActive == true) {
      Navigator.of(context, rootNavigator: true).removeRoute(dialog!);
    }
    stop();
    for (final f in fields) {
      f.clear();
    }
    setState(() {
      allowed = false;
      busy = true;
      tracks = [];
      recording = null;
      status = '无法核对身份或读取播单，请返回重试';
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      if (!busy) {
        stop();
        setState(() {});
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(lock);
    IdentityRepository.receiptScope.removeListener(lock);
    stop();
    for (final f in fields) {
      f.dispose();
    }
    super.dispose();
  }

  Future<void> save(List<Track> next, {bool added = false}) async {
    stop();
    final id = epoch;
    setState(() => busy = true);
    try {
      if (await widget.repo.diaryOwner() != widget.owner) {
        throw StateError('owner');
      }
      if (!live(id)) return;
      final raw = jsonEncode(next.map((t) => t.json()).toList());
      await store.write(key: key, value: raw);
      if (await store.read(key: key) != raw) throw StateError('receipt');
      if (!live(id)) return;
      setState(() {
        tracks = next;
        status = '已保存';
        if (added) {
          rights = false;
          recording = null;
          for (final f in fields) {
            f.clear();
          }
        }
        busy = false;
      });
    } catch (_) {
      if (live(id)) lock();
    }
  }

  Future<void> release() async {
    final old = player, dir = scratch;
    player = null;
    scratch = null;
    try {
      await old?.dispose();
    } finally {
      if (dir != null && await dir.exists()) await dir.delete(recursive: true);
    }
  }

  void stop([String text = '已停止']) {
    epoch++;
    timer?.cancel();
    cap?.cancel();
    mic?.dispose();
    mic = null;
    current = null;
    status = text;
    unawaited(release());
  }

  Future<void> start(List<Track> items, {bool resume = false}) async {
    stop();
    final id = epoch, rate = speed;
    if (limit > 0) {
      timer = Timer(Duration(seconds: limit), () {
        if (live(id)) setState(() => stop('定时已停止'));
      });
    }
    for (final t in items) {
      if (!live(id)) return;
      setState(() {
        current = t;
        status = '准备播放 · ${t.title} ${t.version}';
      });
      try {
        if (await widget.repo.diaryOwner() != widget.owner) {
          if (live(id)) lock();
          return;
        }
        if (!live(id)) return;
        late VideoPlayerController p;
        if (t.link != null) {
          p = VideoPlayerController.networkUrl(Uri.parse(t.link!));
        } else {
          await playlistRecovery;
          final root = await (await _root()).create(recursive: true);
          if (!live(id)) return;
          final dir = await root.createTemp('listen-');
          final file = File('${dir.path}/voice.wav');
          try {
            await file.writeAsBytes(base64Decode(t.audio!));
          } catch (_) {
            await dir.delete(recursive: true);
            rethrow;
          }
          if (!live(id)) {
            await dir.delete(recursive: true);
            return;
          }
          scratch = dir;
          p = VideoPlayerController.file(file);
        }
        player = p;
        await p.initialize().timeout(const Duration(seconds: 15));
        if (!live(id)) return;
        if (resume && t.second > 0) {
          if (Duration(seconds: t.second) >= p.value.duration) {
            throw StateError('position');
          }
          await p.seekTo(Duration(seconds: t.second));
        }
        if (!live(id)) return;
        await p.setPlaybackSpeed(rate);
        if (!live(id)) return;
        await p.play();
        if (!live(id)) return;
        setState(() => status = '正在播放 · ${t.title} ${t.version}');
        final stalled = Stopwatch()..start();
        Duration last = p.value.position;
        // AVPlayer 的首次播放状态回调可能晚于 play 返回，开始走时后再落实一次倍速。
        var applied = rate == 1;
        while (live(id)) {
          await Future<void>.delayed(const Duration(milliseconds: 150));
          if (!live(id)) return;
          if (p.value.hasError || stalled.elapsed.inSeconds > 20) {
            throw StateError('play');
          }
          if (p.value.isCompleted) break;
          if (last != p.value.position) {
            if (!applied && p.value.isPlaying) {
              await p.setPlaybackSpeed(rate);
              if (!live(id)) return;
              applied = true;
            }
            last = p.value.position;
            stalled.reset();
          }
        }
        if (!live(id)) return;
        await release();
      } catch (_) {
        if (live(id)) {
          setState(
            () => stop(t.link == null ? '录音播放失败，请重试' : '请检查联网和书签，重试或替换同版链接'),
          );
        }
        return;
      }
    }
    if (live(id)) setState(() => stop('播放完毕'));
  }

  @visibleForTesting
  void receive(Uint8List pcm) {
    if (allowed && !busy && pcm.length >= 4410 && pcm.length <= 44100 * 30) {
      setState(() {
        recording = base64Encode(wave(pcm).buffer.asUint8List());
        status = '自录已就绪';
      });
    }
  }

  Future<void> record() async {
    stop();
    final r = AudioRecorder();
    setState(() => mic = r);
    try {
      if (!await r.hasPermission()) throw StateError('permission');
      if (mic != r) return;
      final stream = await r.startStream(
        const RecordConfig(
          encoder: AudioEncoder.pcm16bits,
          sampleRate: 22050,
          numChannels: 1,
        ),
      );
      if (mic != r) return;
      cap = Timer(const Duration(seconds: 30), finish);
      final data = BytesBuilder();
      await for (final bytes in stream.timeout(const Duration(seconds: 32))) {
        if (mic != r) return;
        if (data.length + bytes.length <= 44100 * 30) data.add(bytes);
      }
      if (mic != r) return;
      if (data.length < 4410) throw StateError('short');
      receive(data.takeBytes());
    } catch (_) {
      if (mic == r) status = '请检查麦克风权限后重试';
    } finally {
      if (mic == r) {
        cap?.cancel();
        setState(() => mic = null);
        await r.dispose();
      }
    }
  }

  Future<void> finish() async {
    final r = mic;
    try {
      await r?.stop();
    } catch (_) {
      if (r != null && mic == r) setState(() => stop('录音失败'));
    }
  }

  String input(int i) => fields[i].text.trim();
  void add() {
    final min = int.tryParse(input(2));
    if (input(0).isEmpty ||
        input(1).isEmpty ||
        min == null ||
        min < 0 ||
        min > 18 ||
        tracks.any((t) => t.title == input(0) && t.version == input(1))) {
      setState(() => status = '请填标题、独立版本及 0 至 18 岁起听年龄');
      return;
    }
    if (recording == null && (!rights || !validSource(input(3)))) {
      setState(() => status = '请确认使用权并填入 HTTPS 音频直链');
      return;
    }
    save([
      ...tracks,
      Track(
        input(0),
        input(1),
        min,
        recording == null ? input(3) : null,
        audio: recording,
      ),
    ], added: true);
  }

  Future<void> edit(Track t, String action) async {
    final deleting = action == '删除', replace = action == '替换同版链接';
    final next = Track.from(t.json());
    if (current == t &&
        player?.value.isPlaying == true &&
        !replace &&
        !deleting) {
      final position = player!.value.position.inSeconds;
      if (position > 0 && !player!.value.hasError) {
        next.second = position;
      }
    }
    setState(() => stop());
    final id = epoch;
    var value = replace ? '' : next.note;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        dialog = ModalRoute.of<void>(ctx);
        return AlertDialog(
          title: Text('${t.title} · ${t.version}'),
          content: deleting
              ? const Text('删除本机条目、录音、书签和笔记？')
              : TextFormField(
                  initialValue: value,
                  maxLength: replace ? 2048 : 300,
                  onChanged: (v) => value = v.trim(),
                  decoration: InputDecoration(
                    labelText: replace
                        ? '仅填有权使用的同版直链'
                        : '${next.second} 秒 · 自家笔记',
                  ),
                ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text('确认$action'),
            ),
          ],
        );
      },
    );
    if (ok != true || !live(id)) return;
    if (replace) {
      if (!validSource(value)) {
        setState(() => status = '请填写 HTTPS 音频直链');
        return;
      }
      next.link = value;
    } else {
      next.note = value;
    }
    await save([
      for (final old in tracks)
        if (old != t) old else if (!deleting) next,
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final visible = queue(tracks, age);
    final idle = !busy && mic == null;
    Widget button(String label, VoidCallback fn) =>
        TextButton(onPressed: idle ? fn : null, child: Text(label));
    return Scaffold(
      appBar: AppBar(title: const Text('家庭播单')),
      body: SafeArea(
        child: Column(
          children: [
            Text(status),
            if (current != null)
              FilledButton(
                onPressed: () => setState(() => stop()),
                child: const Text('停止播放'),
              ),
            if (allowed)
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      button('儿童模式', () {
                        stop();
                        Navigator.push(
                          context,
                          MaterialPageRoute<void>(
                            builder: (_) =>
                                ChildSetup(widget.repo, widget.owner, tracks),
                          ),
                        );
                      }),
                      const Text('仅本人本机 · 自录可离线。外部节目只存链接，播放需联网。'),
                      for (var i = 0; i < 4; i++)
                        if (i != 3 || recording == null)
                          TextField(
                            enabled: !busy,
                            controller: fields[i],
                            maxLength: i == 3 ? 2048 : 60,
                            decoration: InputDecoration(
                              labelText: const [
                                '标题',
                                '版本或集数',
                                '几岁起听',
                                '外部音频直链',
                              ][i],
                            ),
                          ),
                      if (recording == null)
                        CheckboxListTile(
                          value: rights,
                          onChanged: busy
                              ? null
                              : (v) => setState(() => rights = v!),
                          title: const Text('我有权播放此外部节目'),
                        ),
                      Wrap(
                        children: [
                          if (mic != null)
                            TextButton(
                              onPressed: finish,
                              child: const Text('结束录音'),
                            )
                          else if (recording == null)
                            button('自录（最多 30 秒）', record)
                          else
                            button(
                              '放弃录音',
                              () => setState(() => recording = null),
                            ),
                          button(recording == null ? '添加外部节目' : '添加自录', add),
                        ],
                      ),
                      const Divider(),
                      Wrap(
                        spacing: 12,
                        children: [
                          DropdownButton<int>(
                            value: age,
                            items: [
                              for (int i = 0; i <= 18; i++)
                                DropdownMenuItem(
                                  value: i,
                                  child: Text(i == 18 ? '全部年龄' : '$i 岁可听'),
                                ),
                            ],
                            onChanged: idle
                                ? (v) => setState(() {
                                    stop();
                                    age = v!;
                                  })
                                : null,
                          ),
                          for (final v in [1.0, 1.5, 2.0])
                            ChoiceChip(
                              label: Text('$v 倍'),
                              selected: speed == v,
                              onSelected: idle
                                  ? (_) => setState(() {
                                      stop();
                                      speed = v;
                                    })
                                  : null,
                            ),
                          for (final v in [0, 5, 600, 1800])
                            ChoiceChip(
                              label: Text(
                                v == 0
                                    ? '不限时'
                                    : v == 5
                                    ? '5 秒'
                                    : '${v ~/ 60} 分钟',
                              ),
                              selected: limit == v,
                              onSelected: idle
                                  ? (_) => setState(() {
                                      stop();
                                      limit = v;
                                    })
                                  : null,
                            ),
                          if (visible.isNotEmpty)
                            button('顺序播放', () => start(visible)),
                        ],
                      ),
                      for (final t in visible)
                        Card(
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('${t.title} · ${t.version}'),
                                Text(
                                  '${t.age} 岁起 · ${t.link == null ? "自录" : "联网"} · ${shelfPosition("音频", t.second, 1)}',
                                ),
                                if (t.note.isNotEmpty) Text(t.note),
                                Wrap(
                                  children: [
                                    button('播放', () => start([t])),
                                    if (t.second > 0)
                                      button(
                                        '从书签播放',
                                        () => start([t], resume: true),
                                      ),
                                    button(
                                      current == t ? '记下此刻' : '编辑笔记',
                                      () => edit(t, '保存'),
                                    ),
                                    if (t.link != null)
                                      button('替换同版链接', () => edit(t, '替换同版链接')),
                                    button('删除', () => edit(t, '删除')),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

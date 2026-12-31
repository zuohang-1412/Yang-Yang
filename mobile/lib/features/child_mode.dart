import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_auth/local_auth.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart';

import '../app/design.dart';
import 'child_time.dart';
import 'identity/data/identity_repository.dart';
import 'playlist.dart';

const _store = FlutterSecureStorage(
  iOptions: IOSOptions(
    accessibility: KeychainAccessibility.unlocked_this_device,
  ),
);
const _gateKey = 'yangyang.device.child.v1';
final _active = ValueNotifier<String?>(null);

String childTrackId(Track t) => sha256
    .convert(
      utf8.encode(jsonEncode([t.title, t.version, t.age, t.link, t.audio])),
    )
    .toString();
List<Track> childQueue(List<Track> tracks, int age, Set<String> ids) =>
    queue(tracks, age).where((t) => ids.contains(childTrackId(t))).toList();

Future<bool> _verify() async {
  try {
    return await LocalAuthentication().authenticate(
      localizedReason: '请家长验证设备身份',
    );
  } catch (_) {
    return false;
  }
}

Future<void> _check(IdentityRepository repo, String owner, String slot) async {
  final children = await repo.letterChildren(
    owner,
    IdentityRepository.sessionRevision.value,
  );
  if (!children.any((c) => c.storySlot == slot)) throw StateError('代管权限已变化');
}

class ChildSetup extends StatefulWidget {
  const ChildSetup(this.repo, this.owner, this.tracks, {super.key});
  final IdentityRepository repo;
  final String owner;
  final List<Track> tracks;
  @override
  State<ChildSetup> createState() => _Setup();
}

class _Setup extends State<ChildSetup> with WidgetsBindingObserver {
  List<LetterChild> children = [];
  LetterChild? child;
  final selected = <String>{};
  int age = 0, rest = 15, epoch = 0;
  final fields = List.generate(3, (_) => TextEditingController());
  ReadingLedger ledger = ReadingLedger();
  ReadingSpan? pending;
  String status = '正在核对代管权限';
  bool busy = false;
  String get key =>
      '${IdentityRepository.sessionKey}.reading.${widget.owner}.${child!.storySlot}';
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(clear);
    IdentityRepository.receiptScope.addListener(clear);
    load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(clear);
    IdentityRepository.receiptScope.removeListener(clear);
    for (final f in fields) {
      f.dispose();
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      clear();
    }
  }

  void clear() {
    epoch++;
    for (final f in fields) {
      f.clear();
    }
    setState(() {
      child = null;
      children = [];
      selected.clear();
      pending = null;
      ledger = ReadingLedger();
      busy = false;
      status = '请重新核对代管权限';
    });
  }

  Future<void> load([LetterChild? choice]) async {
    clear();
    final id = epoch;
    try {
      final list = await widget.repo.letterChildren(
        widget.owner,
        IdentityRepository.sessionRevision.value,
      );
      if (!mounted || id != epoch) return;
      if (choice != null) {
        child = list.singleWhere((c) => c.storySlot == choice.storySlot);
        final raw = await _store.read(key: key);
        if (!mounted || id != epoch) return;
        for (final e in jsonDecode(raw ?? '[]')) {
          ledger.add(
            ReadingSpan(e[0], DateTime.parse(e[1]), e[2]),
            reviewed: true,
          );
        }
      }
      setState(() {
        children = list;
        status = list.isEmpty ? '暂无可代管档案' : '仅本人本机，按孩子分别登记';
      });
    } catch (_) {
      if (mounted && id == epoch) clear();
    }
  }

  Future<void> run(bool enter, {bool reviewed = false}) async {
    if (busy || child == null) return;
    final id = epoch;
    bool live() => mounted && id == epoch;
    setState(() => busy = true);
    try {
      if (enter && !await _verify()) {
        if (live()) status = '请先设置设备锁并完成验证';
        return;
      }
      if (!live()) return;
      await _check(widget.repo, widget.owner, child!.storySlot);
      if (!live()) return;
      if (enter) {
        final raw = jsonEncode([
          widget.owner,
          child!.storySlot,
          age,
          selected.toList(),
          DateTime.now().add(Duration(minutes: rest)).millisecondsSinceEpoch,
        ]);
        await _store.write(key: _gateKey, value: raw);
        _active.value = raw;
        return;
      }
      final stamp = fields[1].text.trim();
      final at = DateTime.tryParse('${stamp}Z');
      if (at == null ||
          at.year < 1 ||
          at.toString().substring(0, 16) != stamp) {
        throw const FormatException();
      }
      final span = reviewed
          ? pending!
          : ReadingSpan(fields[0].text, at, int.parse(fields[2].text));
      final now = DateTime.now();
      if (span.end.isAfter(
        DateTime.utc(now.year, now.month, now.day, now.hour, now.minute),
      )) {
        status = '只能登记已结束的时段';
        return;
      }
      final result = ledger.add(span, reviewed: reviewed);
      pending = result == EntryResult.overlap ? span : null;
      status = switch (result) {
        EntryResult.saved => '已登记，重叠时间只计一次',
        EntryResult.duplicate => '已经登记过该片段',
        EntryResult.overlap => '时段重叠，请对照下方记录核对',
      };
      if (result == EntryResult.saved) {
        await _store.write(key: key, value: jsonEncode(ledger.entries));
      }
    } on FormatException {
      if (live()) status = '请填写设备、有效日期时间和 1～1440 分钟';
    } catch (_) {
      if (live()) clear();
    } finally {
      if (live()) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final days = {
      for (final e in ledger.entries) ...[
        e.start,
        e.end.subtract(const Duration(minutes: 1)),
      ],
    }.map((d) => d.toString().substring(0, 10)).toSet();
    return Scaffold(
      appBar: AppBar(title: const Text('儿童模式')),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: AbsorbPointer(
            absorbing: busy,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('0～6 岁由家长代管，不创建登录账号。退出需验证设备身份。'),
                Text(status),
                TextButton(
                  onPressed: () => load(),
                  child: const Text('刷新代管名单'),
                ),
                for (final c in children)
                  TextButton(
                    onPressed: () => load(c),
                    child: Text('${child == c ? "已选 · " : ""}${c.label}'),
                  ),
                if (child != null) ...[
                  DropdownButton<int>(
                    value: age,
                    items: [
                      for (int i = 0; i <= 6; i++)
                        DropdownMenuItem(value: i, child: Text('$i 岁')),
                    ],
                    onChanged: (v) => setState(() {
                      age = v!;
                      selected.clear();
                    }),
                  ),
                  const Text('选择共读故事与课程 · 仅显示家庭播单中适龄内容，请先试听。'),
                  for (final t in queue(widget.tracks, age))
                    CheckboxListTile(
                      title: Text('${t.title} · ${t.version}'),
                      value: selected.contains(childTrackId(t)),
                      onChanged: (v) => setState(() {
                        if (v!) {
                          selected.add(childTrackId(t));
                        } else {
                          selected.remove(childTrackId(t));
                        }
                      }),
                    ),
                  DropdownButton<int>(
                    value: rest,
                    items: [
                      for (final i in [1, 5, 10, 15, 30])
                        DropdownMenuItem(value: i, child: Text('$i 分钟后休息')),
                    ],
                    onChanged: (v) => setState(() => rest = v!),
                  ),
                  FilledButton(
                    onPressed: selected.isEmpty ? null : () => run(true),
                    child: const Text('验证并进入儿童模式'),
                  ),
                  const Divider(),
                  const Text('手动登记 · 按填写的钟面跨日拆分，不跟踪其他应用'),
                  for (int i = 0; i < 3; i++)
                    TextField(
                      controller: fields[i],
                      onChanged: (_) => setState(() => pending = null),
                      decoration: InputDecoration(
                        labelText: const [
                          '设备',
                          '开始时间 YYYY-MM-DD HH:mm',
                          '时长（分钟）',
                        ][i],
                      ),
                    ),
                  TextButton(
                    onPressed: () => run(false),
                    child: const Text('登记时长'),
                  ),
                  if (pending != null)
                    TextButton(
                      onPressed: () => run(false, reviewed: true),
                      child: const Text('已核对，合并重叠时间'),
                    ),
                  for (final d in days)
                    Text('$d · 合计 ${ledger.minutesOn(DateTime.parse(d))} 分钟'),
                  for (final e in ledger.entries)
                    Text(
                      '${e.device} · ${e.start.toString().substring(0, 16)} · ${e.minutes} 分钟',
                    ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// The adult router is unmounted for the entire locked session.
class ChildGate extends StatefulWidget {
  const ChildGate({required this.child, super.key});
  final Widget child;
  @override
  State<ChildGate> createState() => _Gate();
}

class _Gate extends State<ChildGate> {
  bool ready = false, failed = false;
  @override
  void initState() {
    super.initState();
    read();
  }

  Future<void> read() async {
    try {
      _active.value = await _store.read(key: _gateKey);
      if (mounted) setState(() => ready = true);
    } catch (_) {
      if (mounted) setState(() => failed = true);
    }
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<String?>(
    valueListenable: _active,
    builder: (context, value, _) {
      if (ready && value == null) return widget.child;
      return MaterialApp(
        theme: yangTheme(),
        debugShowCheckedModeBanner: false,
        builder: (context, _) => ready
            ? _Room(value!)
            : Scaffold(
                body: Center(
                  child: failed
                      ? TextButton(
                          onPressed: read,
                          child: const Text('重试读取设备状态'),
                        )
                      : null,
                ),
              ),
      );
    },
  );
}

class _Room extends ConsumerStatefulWidget {
  const _Room(this.raw);
  final String raw;
  @override
  ConsumerState<_Room> createState() => _RoomState();
}

class _RoomState extends ConsumerState<_Room> with WidgetsBindingObserver {
  @override
  Future<bool> didPopRoute() async => true;
  @override
  Future<bool> didPushRouteInformation(
    RouteInformation routeInformation,
  ) async => true;
  int epoch = 0;
  List<Track> tracks = [];
  Timer? timer, poll;
  bool resting = false, leaving = false, hidden = false, checking = false;
  VideoPlayerController? player;
  Directory? scratch;
  String message = '正在核对共读内容';
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(lock);
    IdentityRepository.receiptScope.addListener(lock);
    refresh();
    poll = Timer.periodic(const Duration(seconds: 15), (_) {
      if (tracks.isNotEmpty && !checking) refresh();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(lock);
    IdentityRepository.receiptScope.removeListener(lock);
    timer?.cancel();
    poll?.cancel();
    stop();
    super.dispose();
  }

  void stop() {
    epoch++;
    checking = false;
    final p = player, dir = scratch;
    player = null;
    scratch = null;
    unawaited(() async {
      try {
        await p?.dispose();
      } catch (_) {}
      try {
        await dir?.delete(recursive: true);
      } catch (_) {}
    }());
  }

  void lock() {
    stop();
    setState(() {
      tracks = [];
      message = '请家长重新核对';
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    hidden = state != AppLifecycleState.resumed;
    if (hidden) {
      lock();
    } else {
      refresh();
    }
  }

  bool live(int id) => mounted && id == epoch && !hidden && !resting;
  void rest() {
    if (!mounted) return;
    resting = true;
    lock();
  }

  Future<void> refresh({Track? play}) async {
    if (hidden || resting) return;
    if (play != null) stop();
    final id = epoch;
    checking = true;
    try {
      final data = jsonDecode(widget.raw) as List;
      final delay = DateTime.fromMillisecondsSinceEpoch(data[4])
          .difference(DateTime.now());
      if (delay <= Duration.zero) {
        rest();
        return;
      }
      timer ??= Timer(delay, rest);
      final repo = ref.read(identityProvider);
      await _check(repo, data[0], data[1]).timeout(const Duration(seconds: 10));
      if (!live(id)) return;
      final raw = await _store.read(
        key: '${IdentityRepository.sessionKey}.playlist.${data[0]}',
      );
      final list = childQueue(
        [for (final m in jsonDecode(raw ?? '[]')) Track.from(m)],
        data[2],
        Set<String>.from(data[3]),
      );
      if (!live(id)) return;
      if (list.isEmpty || tracks.isNotEmpty && list.length != tracks.length) {
        throw StateError('changed');
      }
      setState(() {
        tracks = list;
        if (player == null) message = '一起听故事';
      });
      if (play == null) return;
      final t = list.firstWhere((e) => childTrackId(e) == childTrackId(play));
      final VideoPlayerController p;
      if (t.audio != null) {
        await playlistRecovery;
        final root = Directory(
          '${(await getTemporaryDirectory()).path}/yangyang-playlist',
        );
        await root.create(recursive: true);
        final dir = await root.createTemp('child-');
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
      } else {
        p = VideoPlayerController.networkUrl(Uri.parse(t.link!));
      }
      player = p;
      await p.initialize().timeout(const Duration(seconds: 10));
      if (!live(id)) return;
      p.addListener(() {
        if (!live(id) || player != p) return;
        if (p.value.hasError || p.value.isCompleted) {
          final failed = p.value.hasError;
          stop();
          setState(() => message = failed ? '播放失败，请家长检查来源' : '播放结束');
        }
      });
      await p.play();
      if (live(id)) setState(() => message = '正在播放 · ${t.title}');
    } catch (_) {
      if (live(id)) lock();
    } finally {
      if (live(id)) checking = false;
    }
  }

  Future<void> leave() async {
    if (leaving) return;
    leaving = true;
    lock();
    try {
      if (!await _verify() || !mounted) return;
      if (hidden) await WidgetsBinding.instance.endOfFrame;
      if (!mounted || hidden) return;
      await _store.delete(key: _gateKey);
      _active.value = null;
    } catch (_) {
      if (mounted) lock();
    } finally {
      leaving = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(identityProvider);
    return PopScope(
      canPop: false,
      child: Scaffold(
        body: SafeArea(
          child: hidden
              ? const SizedBox.shrink()
              : ListView(
                  padding: const EdgeInsets.all(24),
                  children: [
                    Text(
                      resting ? '该休息啦，让眼睛放松一下' : message,
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                    if (!resting && tracks.isEmpty)
                      TextButton(
                        onPressed: () => refresh(),
                        child: const Text('重新核对'),
                      ),
                    for (final t in tracks)
                      FilledButton(
                        onPressed: () => refresh(play: t),
                        child: Text(t.title),
                      ),
                    if (player != null)
                      TextButton(
                        onPressed: () => setState(() {
                          stop();
                          if (player == null) message = '一起听故事';
                        }),
                        child: const Text('停止播放'),
                      ),
                    TextButton(onPressed: leave, child: const Text('家长验证退出')),
                  ],
                ),
        ),
      ),
    );
  }
}

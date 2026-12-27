import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart';

import 'identity/data/identity_repository.dart';
import 'interests.dart' show validRecording;
import 'reminders.dart' show vault;

DateTime Function() envelopeClock = DateTime.now;
Future<XFile?> Function(String)? envelopePicker;

final envelopeChanges = ValueNotifier(0);
String envelopeKey(String owner) => 'envelopes.v1.$owner';
String get envelopeToday =>
    envelopeClock().toLocal().toIso8601String().substring(0, 10);
Future<bool> envelopesDue(IdentityRepository repo, String owner) async {
  final raw = await vault.read(key: envelopeKey(owner));
  if (raw == null ||
      !(jsonDecode(raw) as List).any(
        (r) => Envelope.decode(r).status(envelopeToday) == '到期',
      )) {
    return false;
  }
  await repo.authenticatedOwner(owner, (api, t) => api.childWorks(t));
  return await repo.diaryOwner() == owner;
}

class Envelope {
  const Envelope(this.kind, this.body, this.day, [this.review = '']);
  final String kind, body, day, review;
  String status(String today) => body.isEmpty
      ? '已撤回'
      : day.compareTo(today) <= 0
      ? '到期'
      : '草稿';
  Envelope reschedule(String date) => Envelope(kind, body, date);
  Envelope withdraw() => Envelope(kind, '', day);
  Envelope confirm(String reader, String today) {
    if (status(today) != '到期' || reader.isEmpty) throw StateError('请重新核对');
    return Envelope(kind, body, day, reader);
  }

  bool matches(String reader) =>
      body.isNotEmpty && reader.isNotEmpty && review == reader;
  List<String> toJson() => [kind, body, day, review];
  factory Envelope.decode(List<dynamic> a) => Envelope(a[0], a[1], a[2], a[3]);
}

class Envelopes extends StatefulWidget {
  const Envelopes(this.repo, this.owner, {super.key});
  final IdentityRepository repo;
  final String owner;
  @override
  State<Envelopes> createState() => _EnvelopesState();
}

class _EnvelopesState extends State<Envelopes> with WidgetsBindingObserver {
  final session = IdentityRepository.sessionRevision.value,
      scope = IdentityRepository.receiptScope.value;
  final date = TextEditingController(), text = TextEditingController();
  String get keyName => envelopeKey(widget.owner);
  String get today => envelopeToday;
  String day = '', kind = '文字', message = '', raw = '[]';
  List<Envelope> rows = [];
  List<String> readers = [];
  int? selected;
  int epoch = 0;
  bool busy = false, visible = true, ready = false;
  Timer? timer;
  VideoPlayerController? player;
  Directory? temp;
  bool get current =>
      mounted &&
      session == IdentityRepository.sessionRevision.value &&
      scope == IdentityRepository.receiptScope.value;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(lock);
    IdentityRepository.receiptScope.addListener(lock);
    refresh();
    timer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (current && visible && !busy && day != today) refresh();
    });
  }

  Future<void> closePlayer() async {
    final previous = player, dir = temp;
    player = null;
    temp = null;
    try {
      await previous?.dispose();
    } finally {
      if (dir != null && await dir.exists()) await dir.delete(recursive: true);
    }
  }

  void reset() {
    selected = null;
    readers = [];
    unawaited(closePlayer());
  }

  void lock() {
    epoch++;
    visible = false;
    busy = false;
    ready = false;
    raw = '[]';
    rows = [];
    message = '';
    reset();
    text.clear();
    date.clear();
    setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && current && !visible) {
      visible = true;
      refresh();
    }
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      lock();
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(lock);
    IdentityRepository.receiptScope.removeListener(lock);
    date.dispose();
    text.dispose();
    unawaited(closePlayer());
    super.dispose();
  }

  Future<List<String>> verify() async => widget.repo.authenticatedOwner(
    widget.owner,
    (api, t) async => [
      for (final r in (await api.childWorks(t)).readers) jsonEncode(r.toJson()),
    ],
  );
  Future<void> run(Future<void> Function(bool Function()) action) async {
    if (!current || busy || !visible) return;
    final e = ++epoch;
    bool live() => current && visible && epoch == e;
    setState(() {
      busy = true;
      message = '';
    });
    try {
      await action(live);
    } catch (_) {
      if (live()) {
        reset();
        ready = false;
        message = '未能核验身份、文件或保存结果，请刷新';
      }
    } finally {
      if (live()) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  Future<void> refresh() => run((live) async {
    reset();
    ready = false;
    await verify();
    if (!live()) return;
    final value = await vault.read(key: keyName) ?? '[]';
    if (!live()) return;
    raw = value;
    rows = [for (final a in jsonDecode(raw)) Envelope.decode(a)];
    day = today;
    ready = true;
  });
  bool valid(String d) {
    final parsed = DateTime.tryParse(d);
    return d.length == 10 &&
        parsed != null &&
        parsed.toIso8601String().startsWith(d) &&
        d.compareTo(today) > 0;
  }

  Future<void> save(Envelope item, {int? index, String? reader}) => run((
    live,
  ) async {
    final latest = await verify();
    if (!live()) return;
    if (reader != null &&
        (!latest.contains(reader) ||
            !readers.contains(reader) ||
            selected != index ||
            item.status(today) != '到期')) {
      reset();
      message = '收信人已变化，请重新核对';
      return;
    }
    if ((index == null || item.day != rows[index].day) && !valid(item.day)) {
      message = '请填写未来日期';
      return;
    }
    final next = [...rows];
    if (index == null) {
      next.add(item);
    } else {
      next[index] = item;
    }
    final value = jsonEncode(next);
    if (value.length > 3000000) {
      message = '本机信封空间不足，请撤回不需要的信件';
      return;
    }
    if ((await vault.read(key: keyName) ?? '[]') != raw) throw StateError('刷新');
    if (!live()) return;
    await vault.write(key: keyName, value: value);
    envelopeChanges.value++;
    if (!live()) return;
    if (await vault.read(key: keyName) != value) throw StateError('刷新');
    if (!live()) return;
    reset();
    rows = next;
    raw = value;
    day = today;
    text.clear();
    date.clear();
    message = reader == null ? '已保存' : '本机已核对，未发出邀请';
  });
  Future<void> add() async {
    final d = date.text.trim(), type = kind;
    if (!valid(d)) {
      setState(() => message = '请填写未来日期');
      return;
    }
    if (type == '文字') {
      final body = text.text.trim();
      if (body.isEmpty) {
        setState(() => message = '请填写正文');
        return;
      }
      return save(Envelope(type, body, d));
    }
    final audio = type == '语音', ext = type == '语音' ? 'wav' : 'mp4';
    try {
      final file =
          await (envelopePicker?.call(ext) ??
              openFile(
                acceptedTypeGroups: [
                  XTypeGroup(
                    label: ext,
                    extensions: [ext],
                    mimeTypes: [audio ? 'audio/wav' : 'video/mp4'],
                    uniformTypeIdentifiers: [
                      audio ? 'com.microsoft.waveform-audio' : 'public.mpeg-4',
                    ],
                  ),
                ],
              ));
      if (file == null || !current) return;
      if (await file.length() > 1048576) throw const FormatException();
      final bytes = await file.readAsBytes();
      if (audio
          ? !validRecording(bytes)
          : bytes.length < 32 || ascii.decode(bytes.sublist(4, 8)) != 'ftyp') {
        throw const FormatException();
      }
      if (!current || !visible) return;
      while (current && visible && busy) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      if (current && ready && visible) {
        await save(Envelope(type, base64Encode(bytes), d));
      }
    } catch (_) {
      if (current) setState(() => message = '请选择 1 MiB 内的 PCM WAV 或 MP4');
    }
  }

  Future<void> review(int i) => run((live) async {
    reset();
    final options = await verify();
    if (!live()) return;
    final item = rows[i];
    if (item.kind != '文字') {
      final dir = await (await getTemporaryDirectory()).createTemp('envelope');
      VideoPlayerController? controller;
      try {
        final file = await File(
          '${dir.path}/preview.${item.kind == '语音' ? 'wav' : 'mp4'}',
        ).writeAsBytes(base64Decode(item.body));
        controller = VideoPlayerController.file(file);
        await controller.initialize();
        if (!live()) return;
        player = controller;
        temp = dir;
      } finally {
        if (player != controller || controller == null) {
          await controller?.dispose();
          await dir.delete(recursive: true);
        }
      }
    }
    selected = i;
    readers = options;
  });
  VoidCallback confirmAction(int i, Envelope item, String reader) {
    final ticket = epoch;
    return () {
      if (ticket != epoch ||
          !current ||
          !visible ||
          selected != i ||
          !identical(rows[i], item) ||
          item.status(today) != '到期') {
        return;
      }
      save(item.confirm(reader, today), index: i, reader: reader);
    };
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('未来信封'),
      actions: [
        IconButton(
          onPressed: busy ? null : refresh,
          icon: const Icon(Icons.refresh),
          tooltip: '刷新信封',
        ),
      ],
    ),
    body: !current || !visible
        ? const SizedBox.shrink()
        : SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: AbsorbPointer(
              absorbing: busy,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text('仅本人在这台设备联网核验后查看。到期在此提醒，不自动发送。'),
                  if (message.isNotEmpty) Text(message),
                  if (ready) ...[
                    if (rows.any((r) => r.status(day) == '到期'))
                      const Text('有信到期，请重新核对内容、账号和对方意愿'),
                    TextField(
                      controller: date,
                      decoration: const InputDecoration(
                        labelText: '新建或改期 · YYYY-MM-DD',
                      ),
                    ),
                    Wrap(
                      children: [
                        for (final k in ['文字', '语音', '视频'])
                          ChoiceChip(
                            label: Text(k),
                            selected: kind == k,
                            onSelected: (_) => setState(() => kind = k),
                          ),
                      ],
                    ),
                    if (kind == '文字')
                      TextField(
                        controller: text,
                        maxLength: 2000,
                        decoration: const InputDecoration(labelText: '正文'),
                      ),
                    OutlinedButton(
                      onPressed: add,
                      child: Text(
                        kind == '文字'
                            ? '保存草稿'
                            : '选择并保存 ${kind == '语音' ? 'WAV' : 'MP4'} · ≤1 MiB',
                      ),
                    ),
                    for (final (i, r) in rows.indexed) ...[
                      const Divider(),
                      Text('${r.kind} · ${r.day} · ${r.status(day)}'),
                      if (r.body.isNotEmpty) ...[
                        const Text('未发出邀请'),
                        Wrap(
                          children: [
                            TextButton(
                              onPressed: () => save(
                                r.reschedule(date.text.trim()),
                                index: i,
                              ),
                              child: const Text('改期'),
                            ),
                            TextButton(
                              onPressed: () => save(r.withdraw(), index: i),
                              child: const Text('撤回并清除内容'),
                            ),
                            if (r.status(day) == '到期')
                              TextButton(
                                onPressed: () => review(i),
                                child: const Text('核对内容与收信人'),
                              ),
                          ],
                        ),
                        if (selected == i) ...[
                          if (r.kind == '文字') Text(r.body),
                          if (player != null) ...[
                            if (r.kind == '视频')
                              AspectRatio(
                                aspectRatio: player!.value.aspectRatio,
                                child: VideoPlayer(player!),
                              ),
                            ValueListenableBuilder<VideoPlayerValue>(
                              key: const Key('envelope-playback'),
                              valueListenable: player!,
                              builder: (_, v, child) => Text(
                                v.hasError
                                    ? '无法播放，请重新选择文件'
                                    : v.isCompleted
                                    ? '播放完成'
                                    : '${v.position.inSeconds} / ${v.duration.inSeconds} 秒',
                              ),
                            ),
                            TextButton(
                              onPressed: () => player?.play(),
                              child: const Text('播放核对'),
                            ),
                          ],
                          const Text('请先向对方核实当前账号和意愿。仅记录本机核对结果。'),
                          for (final reader in readers)
                            OutlinedButton(
                              onPressed: confirmAction(i, r, reader),
                              child: Text(
                                '${r.matches(reader) ? '已核对' : '确认'} · ${jsonDecode(reader)['nickname']} · ${jsonDecode(reader)['publicId']}',
                              ),
                            ),
                          for (final reason in ['已换号', '关系变化', '对方拒收'])
                            TextButton(
                              onPressed: () =>
                                  save(r.reschedule(r.day), index: i),
                              child: Text('$reason，停止核对'),
                            ),
                        ],
                      ],
                    ],
                  ],
                ],
              ),
            ),
          ),
  );
}

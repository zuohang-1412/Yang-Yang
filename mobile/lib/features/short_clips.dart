import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';
import 'package:video_player/video_player.dart';

import '../api/client.g.dart';
import 'diary_store.dart' show clipChannel;
import 'growth_movie.dart' show saveMovie;
import 'identity/data/identity_repository.dart';
import 'photo_copies.dart' show candidate;

typedef Cut = ({int index, int start, int end, int speed, bool freeze});

class Timeline {
  const Timeline({
    this.parts = const [],
    this.fade = false,
    this.caption = '',
    this.voice = '',
    this.denoise = false,
  });
  final List<Cut> parts;
  final bool fade, denoise;
  final String caption, voice;
}

class ClipEdits {
  final history = <Timeline>[];
  Timeline current = const Timeline();
  void change({
    List<Cut>? parts,
    bool? fade,
    String? caption,
    String? voice,
    bool? denoise,
  }) {
    history.add(current);
    if (history.length > 40) history.removeAt(0);
    current = Timeline(
      parts: parts ?? current.parts,
      fade: fade ?? current.fade,
      caption: caption ?? current.caption,
      voice: voice ?? current.voice,
      denoise: denoise ?? current.denoise,
    );
  }

  void add(int i) => change(
    parts: [
      ...current.parts,
      (index: i, start: 0, end: 0, speed: 1, freeze: false),
    ],
  );
  void modify({int? start, int? end, int? speed, bool? freeze}) {
    final p = current.parts.last;
    change(
      parts: [
        ...current.parts.take(current.parts.length - 1),
        (
          index: p.index,
          start: start ?? p.start,
          end: end ?? p.end,
          speed: speed ?? p.speed,
          freeze: freeze ?? p.freeze,
        ),
      ],
    );
  }

  void trim(int start, int end) => modify(start: start, end: end);
  void fade() => change(fade: !current.fade);
  void caption(String value) => change(caption: value);
  void voice(String value) => change(voice: value);
  void denoise() => change(denoise: !current.denoise);
  void speed() => modify(speed: 3 - current.parts.last.speed);
  void freeze() => modify(freeze: !current.parts.last.freeze);
  void undo() => current = history.removeLast();
}

Future<String> subtitle(String line) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    const Rect.fromLTWH(0, 0, 320, 48),
    Paint()..color = const Color(0xb0000000),
  );
  final painter = TextPainter(
    text: TextSpan(
      text: line,
      style: const TextStyle(color: Colors.white, fontSize: 16, height: 1.25),
    ),
    textDirection: TextDirection.ltr,
    maxLines: 2,
    textAlign: TextAlign.center,
  )..layout(maxWidth: 312);
  if (painter.didExceedMaxLines || painter.height > 48) {
    painter.dispose();
    recorder.endRecording().dispose();
    throw ArgumentError('字幕过长');
  }
  painter.paint(
    canvas,
    Offset((320 - painter.width) / 2, (48 - painter.height) / 2),
  );
  painter.dispose();
  final picture = recorder.endRecording();
  final image = await picture.toImage(320, 48);
  picture.dispose();
  try {
    return base64Encode(
      (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer
          .asUint8List(),
    );
  } finally {
    image.dispose();
  }
}

Future<Directory> clipFolder() async {
  final root = await getTemporaryDirectory();
  return Directory('${root.path}/short-clips').create();
}

Future<void> recoverClipPreviews() async {
  try {
    final folder = await clipFolder();
    await for (final file in folder.list(followLinks: false)) {
      if (file is File &&
          RegExp(r'^Clip-[0-9a-f-]{36}\.mp4$')
              .hasMatch(file.uri.pathSegments.last)) {
        await file.delete();
      }
    }
  } on FileSystemException {
    // A cache entry can disappear under storage pressure.
  }
}

final clipRecovery = recoverClipPreviews();

class ShortClips extends StatefulWidget {
  const ShortClips({
    super.key,
    required this.owner,
    required this.home,
    required this.repo,
    required this.rows,
    this.destination,
    this.pick,
  });
  final String owner;
  final LocalFamily home;
  final IdentityRepository repo;
  final List<Map<String, dynamic>> rows;
  final Future<Object?> Function(String, Object?)? destination;
  final Future<XFile?> Function()? pick;
  @override
  State<ShortClips> createState() => _Clips();
}

class _Clips extends State<ShortClips> with WidgetsBindingObserver {
  final session = IdentityRepository.sessionRevision.value;
  late final rows = widget.rows
      .where(
        (r) => candidate(
          r,
          widget.owner,
          widget.home.familyId,
          video: r['video'] is String,
        ),
      )
      .toList();
  final recipient = TextEditingController(), caption = TextEditingController();
  final start = TextEditingController(), end = TextEditingController();
  final approvals = <int, PhotoPermissions>{};
  final licensed = <int>{};
  var edits = ClipEdits();
  int epoch = 0, index = 0;
  bool busy = false,
      picking = false,
      confirmed = false,
      voiceOK = false,
      watched = false,
      polling = false;
  String notice = '';
  MaskResult? result;
  VideoPlayerController? player;
  File? temp;
  Uint8List? gif;
  Timer? timer;
  int gifFrames = 0;
  bool get live =>
      mounted && session == IdentityRepository.sessionRevision.value;
  Timeline get cut => edits.current;
  Set<int> get used => cut.parts.map((p) => p.index).toSet();
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(stop);
    timer = Timer.periodic(const Duration(seconds: 3), (_) => poll());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && !picking) stop();
  }

  void clear() {
    final old = player, file = temp, bytes = gif;
    player = null;
    temp = null;
    gif = null;
    result = null;
    confirmed = false;
    watched = false;
    if (bytes != null) unawaited(MemoryImage(bytes).evict());
    unawaited(() async {
      await old?.dispose();
      if (file != null && await file.exists()) await file.delete();
    }());
  }

  @override
  void dispose() {
    timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(stop);
    clear();
    for (final c in [recipient, caption, start, end]) {
      c.dispose();
    }
    super.dispose();
  }

  void stop([String message = '已中断，请重新核对']) {
    if (!mounted) return;
    setState(() {
      epoch++;
      busy = false;
      clear();
      licensed.clear();
      approvals.clear();
      voiceOK = false;
      edits = ClipEdits();
      caption.clear();
      start.clear();
      end.clear();
      if (!live) recipient.clear();
      notice = message;
    });
  }

  void guard(int token) {
    if (!live || token != epoch) throw StateError('cancel');
  }

  CardFrame request(int i, {PhotoSubject? person, bool check = false}) {
    final r = rows[i];
    return CardFrame(
      family: widget.home.familyId,
      member: widget.home.member,
      record: r['id'],
      digest: r['video'] ?? sha256.convert(base64Decode(r['photo'])).toString(),
      mode: r['video'] == null ? 'clip' : 'clipVideo',
      recipient: sha256.convert(utf8.encode(recipient.text.trim())).toString(),
      subject: person?.key ?? '',
      allow: person == null || !person.allowed,
      revision: check || person != null ? approvals[i]!.revision : '',
    );
  }

  Future<PhotoPermissions> query(CardFrame r) =>
      widget.repo.authenticatedOwner(widget.owner, (a, t) => a.cardFrame(r, t));
  Future<void> poll() async {
    if (!live || busy || polling || approvals.isEmpty) return;
    polling = true;
    final token = epoch;
    try {
      for (final i in approvals.keys.toList()) {
        final p = await query(request(i));
        guard(token);
        if (p.revision != approvals[i]?.revision) throw StateError('changed');
      }
    } catch (_) {
      if (live && token == epoch) stop('授权变化，请移除素材后重做');
    } finally {
      polling = false;
    }
  }

  Future<void> run(Future<void> Function(int) action) async {
    if (!live || busy) return;
    final token = ++epoch;
    setState(() {
      busy = true;
      notice = '';
    });
    try {
      await action(token);
      guard(token);
      setState(() => busy = false);
    } catch (_) {
      if (live && token == epoch) stop('未完成，请核对授权、片段范围、素材格式和网络');
    }
  }

  void approve([PhotoSubject? person]) => run((token) async {
    clear();
    final p = await query(request(index, person: person));
    guard(token);
    approvals[index] = p;
    if (person != null && !person.allowed) return;
    if (person != null) {
      licensed.remove(index);
      edits = ClipEdits();
      voiceOK = false;
      sync();
    }
  });
  void sync() {
    caption.text = cut.caption;
    final last = cut.parts.lastOrNull;
    start.text = '${last?.start ?? 0}';
    end.text = '${last?.end ?? 0}';
  }

  void edit(VoidCallback action) => setState(() {
    epoch++;
    clear();
    notice = '';
    final old = cut.voice;
    action();
    if (cut.voice != old) voiceOK = false;
    sync();
  });
  void voice() => run((token) async {
    clear();
    picking = true;
    XFile? file;
    try {
      file =
          await (widget.pick?.call() ??
              openFile(
                acceptedTypeGroups: [
                  const XTypeGroup(
                    label: 'WAV',
                    extensions: ['wav'],
                    mimeTypes: ['audio/wav', 'audio/x-wav'],
                    uniformTypeIdentifiers: ['com.microsoft.waveform-audio'],
                  ),
                ],
              ));
    } finally {
      picking = false;
    }
    guard(token);
    if (file == null) return;
    if (await file.length() > 750000) throw StateError('size');
    final bytes = await file.readAsBytes();
    guard(token);
    edits.voice(base64Encode(bytes));
    voiceOK = false;
  });
  Future<void> verify(int token) async {
    guard(token);
    for (final i in used) {
      await query(request(i, check: true));
      guard(token);
    }
  }

  void render(bool animated) => run((token) async {
    clear();
    final job = ClipJob(
      parts: [
        for (final p in cut.parts)
          ClipPart(
            source: request(p.index, check: true),
            start: p.start,
            end: p.end,
            speed: p.speed,
            freeze: p.freeze,
          ),
      ],
      fade: cut.fade,
      denoise: cut.denoise,
      voice: animated ? '' : cut.voice,
      caption: await subtitle('${cut.caption}\n摄影与制作 · 家人'),
      gif: animated,
    );
    guard(token);
    final media = await widget.repo.authenticatedOwner(
      widget.owner,
      (a, t) => a.makeClip(job, t),
    );
    guard(token);
    await verify(token);
    final bytes = base64Decode(media.data);
    if (animated) {
      final codec = await ui.instantiateImageCodec(bytes);
      final count = codec.frameCount;
      codec.dispose();
      guard(token);
      gifFrames = count;
      gif = bytes;
    } else {
      await clipRecovery;
      final dir = await clipFolder();
      guard(token);
      final file = File('${dir.path}/Clip-${const Uuid().v4()}.mp4');
      try {
        await file.writeAsBytes(bytes, flush: true);
        guard(token);
      } catch (_) {
        if (await file.exists()) await file.delete();
        rethrow;
      }
      temp = file;
      final controller = VideoPlayerController.file(file);
      player = controller;
      await controller.initialize();
      guard(token);
      controller.addListener(() {
        if (live &&
            player == controller &&
            controller.value.isCompleted &&
            !watched) {
          setState(() => watched = true);
        }
      });
    }
    result = media;
  });
  void save() => run((token) async {
    final media = result!;
    await player?.pause();
    Future<Object?> send(String method, [Object? args]) =>
        widget.destination?.call(method, args) ??
        clipChannel.invokeMethod<Object?>(method, args);
    final ok = await saveMovie(
      choose: () async {
        guard(token);
        picking = true;
        try {
          return await send('pickStories') == true;
        } finally {
          picking = false;
        }
      },
      check: () => verify(token),
      write: () async {
        guard(token);
        await send('writeStory', {
          'name': 'Copy.${media.extension}',
          'bytes': base64Decode(media.data),
          'append': false,
        });
      },
      finish: (keep) async {
        await send('finishStories', keep);
      },
    );
    guard(token);
    notice = ok ? '已另存副本，无法收回' : '已取消，保留预览';
  });
  Widget button(String title, VoidCallback? action) =>
      TextButton(onPressed: busy ? null : action, child: Text(title));
  @override
  Widget build(BuildContext context) {
    final p = approvals[index], media = result;
    final allowed =
        p != null && p.subjects.every((s) => s.allowed && s.eligible);
    final ready = used.isNotEmpty && used.every(licensed.contains);
    final last = cut.parts.lastOrNull;
    return Scaffold(
      appBar: AppBar(title: const Text('短片与动图')),
      body: !live || rows.isEmpty
          ? const Text('请先登录并保存本人原片')
          : SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text('最多五段，共 15 秒。仅在本地开发服务合成，原件保留。退出即清空。'),
                  TextField(
                    controller: recipient,
                    enabled: !busy,
                    maxLength: 40,
                    decoration: const InputDecoration(labelText: '准备交给谁'),
                    onChanged: (_) => stop(''),
                  ),
                  DropdownButton<int>(
                    isExpanded: true,
                    value: index,
                    items: [
                      for (var i = 0; i < rows.length; i++)
                        DropdownMenuItem(
                          value: i,
                          child: Text(
                            '${i + 1} · ${rows[i]["video"] == null ? "照片或动图" : "视频"} · ${rows[i]["title"]}',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: busy ? null : (i) => setState(() => index = i!),
                  ),
                  if (p == null)
                    button(
                      '核对短片权限',
                      recipient.text.trim().isEmpty ? null : () => approve(),
                    ),
                  for (final person in p?.subjects ?? <PhotoSubject>[])
                    button(
                      '${person.allowed ? "撤回" : "允许"}短片转交 · ${person.name}',
                      person.eligible ? () => approve(person) : null,
                    ),
                  if (allowed)
                    CheckboxListTile(
                      title: const Text('已核对本项画面和声音的使用许可'),
                      value: licensed.contains(index),
                      onChanged: busy
                          ? null
                          : (v) {
                              if (v == true) {
                                setState(() => licensed.add(index));
                              } else {
                                stop('已撤销素材许可');
                              }
                            },
                    ),
                  if (licensed.contains(index))
                    button(
                      '追加片段',
                      cut.parts.length < 5
                          ? () => edit(() => edits.add(index))
                          : null,
                    ),
                  for (final (i, c) in cut.parts.indexed)
                    Text(
                      '第${i + 1}段 · 素材${c.index + 1} · ${c.start} 至 ${c.end == 0 ? "末尾" : c.end} · ${c.freeze ? "定格" : "${c.speed}倍"}',
                    ),
                  if (last != null) ...[
                    const Text('编辑最后一段，单位 0.1 秒。结束填 0 表示到末尾。'),
                    Row(
                      children: [
                        for (final field in [start, end])
                          Expanded(
                            child: TextField(
                              enabled: !busy,
                              controller: field,
                              onChanged: (_) => setState(clear),
                              keyboardType: TextInputType.number,
                              decoration: InputDecoration(
                                labelText: field == start ? '开始' : '结束',
                              ),
                            ),
                          ),
                      ],
                    ),
                    Wrap(
                      children: [
                        button('剪裁', () {
                          final a = int.tryParse(start.text),
                              b = int.tryParse(end.text);
                          if (a == null ||
                              b == null ||
                              a < 0 ||
                              a >= 150 ||
                              b > 150 ||
                              b < 0 ||
                              b != 0 && b <= a) {
                            setState(() => notice = '请核对时间范围');
                            return;
                          }
                          edit(() => edits.trim(a, b));
                        }),
                        button(
                          last.speed == 1 ? '两倍速' : '原速',
                          last.freeze ? null : () => edit(edits.speed),
                        ),
                        button(
                          last.freeze ? '取消截帧' : '截帧定格一秒',
                          () => edit(edits.freeze),
                        ),
                        if (cut.parts.length > 1)
                          button(
                            cut.fade ? '移除转场' : '淡化转场',
                            () => edit(edits.fade),
                          ),
                        button(
                          cut.denoise ? '关闭降噪' : '降低轻噪声',
                          () => edit(edits.denoise),
                        ),
                      ],
                    ),
                    TextField(
                      enabled: !busy,
                      controller: caption,
                      onChanged: (_) => setState(clear),
                      maxLength: 14,
                      decoration: const InputDecoration(labelText: '全片字幕'),
                    ),
                    button(
                      '应用字幕',
                      () => edit(() => edits.caption(caption.text.trim())),
                    ),
                    button('选择配音 WAV', voice),
                    const Text('单声道 24 kHz、16 位，最多 15 秒。从开头混入，超出部分截断。'),
                    if (cut.voice.isNotEmpty) ...[
                      CheckboxListTile(
                        title: const Text('已核对配音许可，同意交给本地服务合成'),
                        value: voiceOK,
                        onChanged: busy
                            ? null
                            : (v) {
                                if (v == true) {
                                  setState(() => voiceOK = true);
                                } else {
                                  stop('配音许可已撤销');
                                }
                              },
                      ),
                      button('移除配音', () => edit(() => edits.voice(''))),
                    ],
                    button(
                      '撤销上一步',
                      edits.history.isEmpty ? null : () => edit(edits.undo),
                    ),
                    if (ready)
                      Wrap(
                        children: [
                          button(
                            '预览 MP4',
                            cut.voice.isEmpty || voiceOK
                                ? () => render(false)
                                : null,
                          ),
                          button('预览无声 GIF', () => render(true)),
                        ],
                      ),
                  ],
                  if (media != null) ...[
                    if (player != null) ...[
                      AspectRatio(aspectRatio: 1, child: VideoPlayer(player!)),
                      button('播放完整短片', () async {
                        final c = player!;
                        await c.seekTo(Duration.zero);
                        if (c == player) await c.play();
                      }),
                    ] else
                      Image.memory(
                        gif!,
                        frameBuilder: (context, child, frame, sync) {
                          if (frame != null &&
                              frame >= gifFrames - 1 &&
                              !watched) {
                            mark(media);
                          }
                          return child;
                        },
                      ),
                    Row(
                      children: [
                        for (final f in media.frames)
                          Expanded(child: Image.memory(base64Decode(f.image))),
                      ],
                    ),
                    const Text('左为首帧，右为末帧。无位置和原件链接。'),
                    CheckboxListTile(
                      title: Text(
                        '已核对全片、校名、人物、声音、位置与 Copy.${media.extension}，同意转交给${recipient.text.trim()}',
                      ),
                      value: confirmed,
                      onChanged: busy || !watched
                          ? null
                          : (v) => setState(() => confirmed = v!),
                    ),
                    if (confirmed && watched) button('另存副本', save),
                  ],
                  Text(notice),
                  TextButton(
                    onPressed: () => stop('已取消'),
                    child: const Text('取消并清空'),
                  ),
                ],
              ),
            ),
    );
  }

  void mark(MaskResult media) =>
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (live && result == media && !watched) setState(() => watched = true);
      });
}

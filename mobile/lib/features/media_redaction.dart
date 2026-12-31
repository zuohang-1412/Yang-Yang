import 'dart:io';

import 'package:uuid/uuid.dart';
import 'package:video_player/video_player.dart';

import 'short_clips.dart' show clipFolder, clipRecovery;
import 'sharing.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:material_ui/material_ui.dart';

import '../api/client.g.dart';
import 'diary_store.dart' show clipChannel;
import 'growth_movie.dart' show saveMovie;
import 'identity/data/identity_repository.dart';
import 'photo_copies.dart' show candidate;

MaskBox? maskArea(Offset a, Offset b, Size size) {
  final rect = Rect.fromPoints(a, b).intersect(Offset.zero & size);
  if (rect.isEmpty) return null;
  return MaskBox(
    left: (10000 * rect.left / size.width).floor(),
    top: (10000 * rect.top / size.height).floor(),
    right: (10000 * rect.right / size.width).ceil().clamp(1, 10000),
    bottom: (10000 * rect.bottom / size.height).ceil().clamp(1, 10000),
  );
}

class MediaRedaction extends StatefulWidget {
  const MediaRedaction({
    super.key,
    required this.owner,
    required this.home,
    required this.repo,
    required this.rows,
    this.destination,
    this.sharingNote,
    this.sourceVersion,
  });
  final String? sharingNote;
  final int? sourceVersion;
  final String owner;
  final LocalFamily home;
  final IdentityRepository repo;
  final List<Map<String, dynamic>> rows;
  final Future<Object?> Function(String, Object?)? destination;
  @override
  State<MediaRedaction> createState() => _Redaction();
}

class _Redaction extends State<MediaRedaction> with WidgetsBindingObserver {
  bool get sharing => widget.sharingNote != null;
  VideoPlayerController? player;
  File? temporary;
  bool watched = false, accepted = false;
  String? audience, repost;

  void discard() {
    final controller = player, file = temporary;
    player = null;
    temporary = null;
    watched = accepted = false;
    audience = repost = null;
    seen.clear();
    if (controller != null || file != null) {
      unawaited(() async {
        try {
          await controller?.dispose();
        } finally {
          if (file != null) {
            try {
              await file.delete();
            } on FileSystemException {
              /* cold start recovery */
            }
          }
        }
      }());
    }
  }

  Future<void> preparePlayer(MaskResult media, int token) async {
    await clipRecovery;
    final dir = await clipFolder();
    guard(token);
    final file = File('${dir.path}/Clip-${const Uuid().v4()}.mp4');
    try {
      await file.writeAsBytes(base64Decode(media.data), flush: true);
      guard(token);
    } catch (_) {
      if (await file.exists()) await file.delete();
      rethrow;
    }
    temporary = file;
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

  final recipient = TextEditingController();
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
  int epoch = 0, index = 0, frame = 0;
  String notice = '';
  bool busy = false, picking = false, confirmed = false, polling = false;
  PhotoPermissions? permissions;
  MaskResult? result;
  final boxes = <MaskBox>[];
  Offset? start;
  final seen = <int>{};
  bool get inspected =>
      finished && seen.contains(0) && seen.contains(result!.frames.length - 1);

  Widget preview(MaskResult media, int number) => Image.memory(
    pixels!,
    fit: BoxFit.fill,
    frameBuilder: (context, child, decoded, sync) {
      if (decoded != null && finished && !seen.contains(number)) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (live && result == media && frame == number && seen.add(number)) {
            setState(() {});
          }
        });
      }
      return child;
    },
  );
  Uint8List? _pixels;
  Uint8List? get pixels => _pixels;
  set pixels(Uint8List? next) {
    if (_pixels != null) unawaited(MemoryImage(_pixels!).evict());
    _pixels = next;
  }

  Timer? timer;
  bool get live =>
      mounted && session == IdentityRepository.sessionRevision.value;
  bool get finished => result?.data.isNotEmpty ?? false;
  bool get allowed =>
      permissions?.subjects.every((p) => p.eligible && p.allowed) ?? false;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(stop);
    timer = Timer.periodic(const Duration(seconds: 3), (_) => poll());
  }

  @override
  void dispose() {
    discard();
    pixels = null;
    timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(stop);
    recipient.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && !picking) stop();
  }

  void stop([String message = '已中断，请重新核对']) {
    if (!mounted) return;
    setState(() {
      epoch++;
      discard();
      busy = false;
      confirmed = false;
      permissions = null;
      result = null;
      pixels = null;
      boxes.clear();
      frame = 0;
      start = null;
      notice = message;
      if (!live) recipient.clear();
    });
  }

  void guard(int token) {
    if (!live || token != epoch) throw StateError('cancel');
  }

  CardFrame request({String revision = '', PhotoSubject? person}) {
    final r = rows[index];
    return CardFrame(
      family: widget.home.familyId,
      member: widget.home.member,
      record: r['id'],
      digest: r['video'] ?? sha256.convert(base64Decode(r['photo'])).toString(),
      mode: r['video'] == null ? 'mask' : 'maskVideo',
      recipient: sha256
          .convert(
            utf8.encode(
              sharing ? 'community-private-check-v1' : recipient.text.trim(),
            ),
          )
          .toString(),
      subject: person?.key ?? '',
      revision: revision,
      allow: person == null || !person.allowed,
    );
  }

  Future<PhotoPermissions> query(CardFrame req) async {
    final state = await widget.repo.authenticatedOwner(
      widget.owner,
      (api, t) => api.cardFrame(req, t),
    );
    if (sharing) {
      if (state.subjects.isNotEmpty) throw const FormatException();
      final record = await widget.repo.authenticatedOwner(
        widget.owner,
        (api, t) => api.readPrivateRecord(
          RecordKey(kind: 'diary', record: req.record),
          t,
        ),
      );
      if (!shareable(
        jsonDecode(record.payload),
        record.version,
        widget.sourceVersion!,
      )) {
        throw const FormatException();
      }
    }
    return state;
  }

  Future<void> poll() async {
    if (!live || busy || polling || permissions == null) return;
    polling = true;
    final token = epoch;
    try {
      final p = await query(request());
      guard(token);
      if (p.revision != permissions?.revision) stop();
    } catch (_) {
      if (live && epoch == token) stop();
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
      if (live && epoch == token) stop('未完成，请核对权限、网络、素材大小和保存位置。');
    }
  }

  void approve([PhotoSubject? person]) => run((token) async {
    final p = await query(
      request(
        revision: person == null ? '' : permissions!.revision,
        person: person,
      ),
    );
    guard(token);
    permissions = p;
    result = null;
    pixels = null;
    confirmed = false;
    boxes.clear();
    start = null;
  });
  void showFrame(int n) {
    frame = n;
    start = null;
    pixels = base64Decode(result!.frames[n].image);
  }

  void render(bool export) => run((token) async {
    final r = request(revision: permissions!.revision);
    if (sharing) {
      discard();
      confirmed = false;
      result = null;
      pixels = null;
    }
    final job = MaskJob(
      family: r.family,
      member: r.member,
      record: r.record,
      digest: r.digest,
      mode: r.mode,
      recipient: r.recipient,
      revision: r.revision,
      allow: true,
      boxes: export ? List.of(boxes) : [],
    );
    final response = await widget.repo.authenticatedOwner(
      widget.owner,
      (api, t) => api.redactMedia(job, t),
    );
    guard(token);
    await query(r);
    guard(token);
    if (sharing && export && response.extension == 'mp4') {
      await preparePlayer(response, token);
    }
    guard(token);
    seen.clear();
    result = response;
    confirmed = false;
    showFrame(0);
  });
  void save() => run((token) async {
    final r = request(revision: permissions!.revision);
    final media = result!;
    Future<void> verify() async {
      guard(token);
      await query(r);
      guard(token);
    }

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
      check: verify,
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
    notice = ok ? '已另存 Copy.${media.extension} · 未发送' : '已取消，未另存';
  });
  Widget canvas(MaskResult m) => Center(
    child: SizedBox(
      width: (300 * m.width / m.height).clamp(1, 520).toDouble(),
      child: AspectRatio(
        aspectRatio: m.width / m.height,
        child: LayoutBuilder(
          builder: (context, c) {
            final s = c.biggest;
            return GestureDetector(
              key: const Key('mask-canvas'),
              onTapUp: busy || finished
                  ? null
                  : (e) => setState(() {
                      if (start == null) {
                        start = Offset(
                          e.localPosition.dx / s.width,
                          e.localPosition.dy / s.height,
                        );
                        return;
                      }
                      final area = maskArea(
                        start!.scale(s.width, s.height),
                        e.localPosition,
                        s,
                      );
                      if (area != null && boxes.length < 16) boxes.add(area);
                      start = null;
                    }),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  preview(m, frame),
                  if (!finished)
                    for (final b in boxes)
                      Positioned.fromRect(
                        rect: Rect.fromLTRB(
                          s.width * b.left / 10000,
                          s.height * b.top / 10000,
                          s.width * b.right / 10000,
                          s.height * b.bottom / 10000,
                        ),
                        child: const ColoredBox(color: Color(0xff000000)),
                      ),
                  if (start != null)
                    Positioned(
                      left: start!.dx * s.width - 6,
                      top: start!.dy * s.height - 6,
                      child: const Icon(
                        Icons.add,
                        size: 14,
                        color: Color(0xffff6600),
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ),
    ),
  );
  @override
  Widget build(BuildContext context) {
    final m = result;
    return Scaffold(
      appBar: AppBar(title: Text(sharing ? '分享稿预览' : '照片与视频遮挡')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              '只处理本人已同步的日记原件。服务端逐帧遮挡，移除声音、位置和原名。动图与视频限 150 帧，最长边 640，视频按平均帧率输出。',
            ),
            if (rows.isEmpty)
              const Text('暂无可用原片')
            else if (live) ...[
              if (sharing) ...[
                Text(widget.sharingNote!),
                const Text(
                  '只选无人物、无儿童照片、无敏感附件的本人作品。原声及字轨全部移除。核对封面、首末帧和画面内文字，不合适请取消。',
                ),
              ] else ...[
                DropdownButton<int>(
                  isExpanded: true,
                  value: index,
                  items: [
                    for (final (i, r) in rows.indexed)
                      DropdownMenuItem(
                        value: i,
                        child: Text(
                          '${i + 1} · ${r['video'] == null ? "照片或动图" : "视频"} ${r['occurredAt'] ?? r['title'] ?? ""}',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: busy
                      ? null
                      : (i) {
                          if (i != null) {
                            index = i;
                            stop('');
                          }
                        },
                ),
                TextField(
                  controller: recipient,
                  enabled: !busy,
                  decoration: const InputDecoration(labelText: '准备交给谁'),
                  maxLength: 40,
                  onChanged: (_) => stop(''),
                ),
              ],
              if (permissions == null)
                FilledButton(
                  onPressed: busy || !sharing && recipient.text.trim().isEmpty
                      ? null
                      : () => approve(),
                  child: const Text('核对转交权限'),
                ),
              for (final p in permissions?.subjects ?? <PhotoSubject>[])
                TextButton(
                  onPressed: busy || !p.eligible ? null : () => approve(p),
                  child: Text(
                    '${p.allowed ? "撤回" : "允许"}转交 · ${p.name}${p.eligible ? "" : "（无权代为决定）"}',
                  ),
                ),
              if (allowed && m == null)
                FilledButton(
                  onPressed: busy ? null : () => render(false),
                  child: const Text('查看原片'),
                ),
              if (m != null) ...[
                Text(
                  finished
                      ? '成品预览 · 无声 · ${m.extension}'
                      : '依次点选矩形对角，遮住校名、门牌或人物的完整移动范围。所有帧共用，已选 ${boxes.length}/16。',
                ),
                canvas(m),
                Text(
                  '第 ${frame + 1} / ${m.frames.length} 帧${frame == 0 ? " · 封面" : ""}${frame == m.frames.length - 1 ? " · 末帧" : ""}',
                  textAlign: TextAlign.center,
                ),
                if (m.frames.length > 1) ...[
                  Slider(
                    value: frame.toDouble(),
                    max: m.frames.length - 1.0,
                    divisions: m.frames.length - 1,
                    onChanged: busy
                        ? null
                        : (v) => setState(() => showFrame(v.round())),
                  ),
                  Wrap(
                    alignment: WrapAlignment.center,
                    children: [
                      for (final (name, n) in [
                        ('首帧', 0),
                        ('上一帧', frame - 1),
                        ('下一帧', frame + 1),
                        ('末帧', m.frames.length - 1),
                      ])
                        TextButton(
                          onPressed: busy || n < 0 || n >= m.frames.length
                              ? null
                              : () => setState(() => showFrame(n)),
                          child: Text(name),
                        ),
                    ],
                  ),
                ],
                if (!finished) ...[
                  TextButton(
                    onPressed: busy || boxes.isEmpty && start == null
                        ? null
                        : () => setState(() {
                            if (start == null) boxes.removeLast();
                            start = null;
                          }),
                    child: const Text('撤销上一步'),
                  ),
                  FilledButton(
                    onPressed: busy || boxes.isEmpty || start != null
                        ? null
                        : () => render(true),
                    child: const Text('生成遮挡预览'),
                  ),
                ] else ...[
                  TextButton(
                    onPressed: busy ? null : () => render(false),
                    child: const Text('返回调整'),
                  ),
                  if (!inspected) const Text('请打开成品首帧和末帧，并逐帧核对中间的移动范围。'),
                  if (sharing) ...[
                    Text('Share.${m.extension} · 无位置、原件地址、原声及外挂字幕'),
                    if (player != null) ...[
                      AspectRatio(
                        aspectRatio: player!.value.aspectRatio,
                        child: VideoPlayer(player!),
                      ),
                      OutlinedButton(
                        onPressed: busy
                            ? null
                            : () => run((token) async {
                                final p = player!;
                                await query(
                                  request(revision: permissions!.revision),
                                );
                                guard(token);
                                await p.seekTo(Duration.zero);
                                guard(token);
                                await p.play();
                              }),
                        child: Text(watched ? '再次回放' : '回放无声副本'),
                      ),
                    ],
                    CheckboxListTile(
                      value: confirmed,
                      onChanged:
                          busy || !inspected || player != null && !watched
                          ? null
                          : (v) => setState(() {
                              confirmed = v == true;
                              accepted = false;
                            }),
                      title: const Text('已核对权利、文字、画面、音轨、位置和文件名，未含儿童或敏感资料'),
                    ),
                    const Text('拟分享给谁'),
                    Wrap(
                      children: [
                        for (final a in ['社区成员', '仅本人'])
                          ChoiceChip(
                            label: Text(a),
                            selected: audience == a,
                            onSelected: busy
                                ? null
                                : (_) => setState(() {
                                    audience = a;
                                    repost = null;
                                    accepted = false;
                                  }),
                          ),
                      ],
                    ),
                    const Text('转载范围'),
                    Wrap(
                      children: [
                        for (final r in [
                          '禁止转载',
                          if (audience == '社区成员') '仅站内转载',
                        ])
                          ChoiceChip(
                            label: Text(r),
                            selected: repost == r,
                            onSelected: busy
                                ? null
                                : (_) => setState(() {
                                    repost = r;
                                    accepted = false;
                                  }),
                          ),
                      ],
                    ),
                    FilledButton(
                      onPressed:
                          busy ||
                              !confirmed ||
                              !inspected ||
                              audience == null ||
                              repost == null
                          ? null
                          : () => run((token) async {
                              await query(
                                request(revision: permissions!.revision),
                              );
                              guard(token);
                              accepted = true;
                            }),
                      child: const Text('本人确认范围'),
                    ),
                    if (accepted) Text('已确认 · $audience · $repost · 未送审'),
                    const Text('审核通过且社区开放才可公开。当前只保留本机文字稿。'),
                  ] else ...[
                    CheckboxListTile(
                      value: confirmed,
                      onChanged: busy || !inspected
                          ? null
                          : (v) => setState(() => confirmed = v == true),
                      title: const Text('已取得所有人的转交同意，逐帧检查过边缘、封面与末帧。另存后无法收回。'),
                    ),
                    FilledButton(
                      onPressed: busy || !confirmed || !inspected ? null : save,
                      child: const Text('另存无声副本'),
                    ),
                  ],
                ],
              ],
              if (busy) const Text('正在处理…'),
              if (permissions != null || busy)
                TextButton(
                  onPressed: picking ? null : () => stop('已取消处理'),
                  child: const Text('取消处理'),
                ),
            ],
            Text(notice),
          ],
        ),
      ),
    );
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';
import 'package:uuid/uuid.dart';

import '../api/client.g.dart';
import 'identity/data/identity_repository.dart';
import 'reminders.dart' show vault;

Future<XFile?> Function(String)? interestPicker;
Future<ShareResult> Function(ShareParams)? interestDelivery;

bool validCourse(String s) {
  final u = Uri.tryParse(s);
  return u != null &&
      u.scheme == 'https' &&
      u.host.isNotEmpty &&
      u.userInfo.isEmpty &&
      !s.contains(RegExp(r'\s'));
}

bool validRecording(Uint8List bytes) {
  if (bytes.length <= 44) return false;
  final b = ByteData.sublistView(bytes);
  int word(int i) => b.getUint32(i, Endian.little);
  int small(int i) => b.getUint16(i, Endian.little);
  String tag(int i) => String.fromCharCodes(bytes.sublist(i, i + 4));
  return tag(0) == 'RIFF' &&
      word(4) == bytes.length - 8 &&
      tag(8) == 'WAVE' &&
      tag(12) == 'fmt ' &&
      word(16) == 16 &&
      small(20) == 1 &&
      [1, 2].contains(small(22)) &&
      word(24) > 0 &&
      [8, 16].contains(small(34)) &&
      small(32) * 8 == small(22) * small(34) &&
      word(28) == word(24) * small(32) &&
      tag(36) == 'data' &&
      word(40) == bytes.length - 44 &&
      word(40) % small(32) == 0;
}

class Interests extends StatefulWidget {
  const Interests(this.repo, this.owner, {super.key});
  final IdentityRepository repo;
  final String owner;
  @override
  State<Interests> createState() => _InterestsState();
}

typedef _Item = Map<String, dynamic>;

class _InterestsState extends State<Interests> with WidgetsBindingObserver {
  final session = IdentityRepository.sessionRevision.value;
  final scope = IdentityRepository.receiptScope.value;
  String get storage => 'interests.v1.${widget.owner}';
  final input = TextEditingController();
  final excerpt = TextEditingController();
  List<_Item> rows = [];
  List<_Item>? undo;
  List<WorkReader> readers = [];
  InterestBoard? board;
  String kind = '书摘', message = '';
  _Item? chosen;
  InterestCopy? preview;
  bool busy = false, visible = true, ready = false;
  int epoch = 0;
  Timer? timer;
  bool get current =>
      mounted &&
      session == IdentityRepository.sessionRevision.value &&
      scope == IdentityRepository.receiptScope.value;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(clear);
    IdentityRepository.receiptScope.addListener(clear);
    refresh();
  }

  Completer<void>? resume;
  Future<void>? reload;
  bool picking = false;
  void clear() {
    epoch++;
    timer?.cancel();
    input.clear();
    excerpt.clear();
    setState(() {
      rows = [];
      undo = null;
      readers = [];
      board = null;
      chosen = null;
      preview = null;
      message = '';
      visible = false;
      ready = false;
      busy = false;
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && current && !visible) {
      visible = true;
      refresh();
      resume?.complete();
      resume = null;
    }
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      resume ??= Completer<void>();
      clear();
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(clear);
    IdentityRepository.receiptScope.removeListener(clear);
    input.dispose();
    excerpt.dispose();
    super.dispose();
  }

  Future<void> run(Future<void> Function(bool Function()) action) async {
    if (busy || !current || !visible) return;
    final e = ++epoch;
    bool live() => current && visible && e == epoch;
    setState(() {
      busy = true;
      message = '';
    });
    try {
      await action(live);
    } catch (_) {
      if (live()) message = '操作未确认，请刷新核对后重试';
    } finally {
      if (live()) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  Future<void> load(bool Function() live) async {
    ready = false;
    board = null;
    readers = [];
    preview = null;
    chosen = null;
    excerpt.clear();
    final data = await widget.repo.authenticatedOwner(
      widget.owner,
      (api, t) async => (await api.childWorks(t), await api.interests(t)),
    );
    if (!live()) return;
    final raw = await vault.read(key: storage);
    if (!live()) return;
    rows = (jsonDecode(raw ?? '[]') as List).cast<_Item>();
    board = data.$2;
    readers = data.$1.readers;
    ready = true;
    timer?.cancel();
    timer = Timer(const Duration(seconds: 30), () {
      if (current) {
        setState(() {
          board = null;
          readers = [];
          preview = null;
        });
      }
    });
  }

  void refresh() => reload = run(load);
  Future<void> save(
    List<_Item> next,
    bool Function() live, {
    bool reverting = false,
  }) async {
    if (!live()) return;
    final original = await vault.read(key: storage);
    if (!live() || !ready) return;
    if ((original ?? '[]') != jsonEncode(rows)) throw StateError('stale');
    final raw = jsonEncode(next);
    if (raw.length > 4000000) {
      message = '本机档案已满，请先导出并整理';
      return;
    }
    await vault.write(key: storage, value: raw);
    if (await vault.read(key: storage) != raw) throw StateError('write');
    if (!live()) return;
    undo = reverting ? null : rows;
    rows = next;
    input.clear();
    message = '已保存到本机';
  }

  void add() async {
    final text = input.text.trim();
    final type = kind;
    if (text.isEmpty || type == '课程链接' && !validCourse(text)) {
      setState(() => message = '请填写内容，课程请用完整 HTTPS 链接');
      return;
    }
    final item = <String, dynamic>{'kind': type, 'text': text};
    if (type == '原作' || type == '录音') {
      final audio = type == '录音';
      final ext = audio ? 'wav' : 'png';
      if (picking) return;
      picking = true;
      try {
        final file =
            await (interestPicker?.call(ext) ??
                openFile(
                  acceptedTypeGroups: [
                    XTypeGroup(
                      label: ext,
                      extensions: [ext],
                      mimeTypes: [audio ? 'audio/wav' : 'image/png'],
                      uniformTypeIdentifiers: [
                        audio ? 'com.microsoft.waveform-audio' : 'public.png',
                      ],
                    ),
                  ],
                ));
        if (!current) return;
        await resume?.future.timeout(const Duration(seconds: 60));
        await reload;
        if (file == null || !current || !visible) return;
        if (busy) throw StateError("busy");
        await run((live) async {
          await load(live);
          if (!live() || !ready) return;
          if (await file.length() > 524288) {
            message = '请选择 512 KiB 以内的文件';
            return;
          }
          final bytes = await file.readAsBytes();
          if (audio
              ? !validRecording(bytes)
              : !bytes.take(8).join(',').contains('137,80,78,71,13,10,26,10')) {
            message = '请选择 PNG 原作或标准 PCM WAV 录音';
            return;
          }
          if (!audio) {
            final codec = await ui.instantiateImageCodec(
              bytes,
              targetWidth: 160,
            );
            try {
              (await codec.getNextFrame()).image.dispose();
            } finally {
              codec.dispose();
            }
          }
          item['data'] = base64Encode(bytes);
          item['ext'] = ext;
          await save([...rows, item], live);
        });
      } catch (_) {
        if (current) setState(() => message = '未能导入，请刷新后重试');
      } finally {
        picking = false;
      }
    } else {
      await run((live) => save([...rows, item], live));
    }
  }

  void export(_Item row) => run((live) async {
    final ext = row['ext'] ?? 'txt';
    final bytes = row['data'] == null
        ? utf8.encode(row['text'])
        : base64Decode(row['data']);
    final box = context.findRenderObject() as RenderBox;
    final file = XFile.fromData(
      bytes,
      name: 'interest.$ext',
      mimeType: ext == 'txt'
          ? 'text/plain'
          : ext == 'wav'
          ? 'audio/wav'
          : 'image/png',
    );
    if (!live()) return;
    final result = await (interestDelivery ?? SharePlus.instance.share)(
      ShareParams(
        files: [file],
        fileNameOverrides: ['interest.$ext'],
        sharePositionOrigin: box.localToGlobal(Offset.zero) & box.size,
      ),
    );
    if (live()) {
      message = result.status == ShareResultStatus.success ? '已交给系统' : '未确认导出';
    }
  });
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('兴趣档案'),
      actions: [
        IconButton(
          onPressed: busy ? null : refresh,
          icon: const Icon(Icons.refresh),
          tooltip: '刷新精选',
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
                  if (busy) const LinearProgressIndicator(),
                  if (message.isNotEmpty) Text(message),
                  if (ready && chosen == null) ...[
                    const Text('原件仅保存在本机。单项导出会交给系统，外部副本无法撤回。'),
                    Wrap(
                      children: [
                        for (final k in ['书摘', '课程链接', '原作', '录音', '阶段回顾'])
                          ChoiceChip(
                            label: Text(k),
                            selected: kind == k,
                            onSelected: (_) => setState(() {
                              kind = k;
                              input.clear();
                            }),
                          ),
                      ],
                    ),
                    TextField(
                      controller: input,
                      maxLength: 500,
                      decoration: InputDecoration(
                        labelText: ['原作', '录音'].contains(kind)
                            ? '标题 · PNG 或标准 PCM WAV，限 512 KiB'
                            : kind,
                      ),
                    ),
                    FilledButton(onPressed: add, child: const Text('保存这一项')),
                    TextButton(
                      onPressed: undo == null
                          ? null
                          : () => run(
                              (live) => save(undo!, live, reverting: true),
                            ),
                      child: const Text('撤销上次操作'),
                    ),
                    for (final (i, row) in rows.indexed) ...[
                      const Divider(),
                      Text('${i + 1} · ${row["kind"]}'),
                      Text(row['text']),
                      if (row['ext'] == 'png')
                        Image.memory(base64Decode(row['data']), height: 96),
                      if (row['data'] != null)
                        Text('${base64Decode(row["data"]).length} 字节'),
                      Wrap(
                        children: [
                          if (i > 0)
                            TextButton(
                              onPressed: () => run(
                                (live) => save(
                                  [...rows]
                                    ..removeAt(i)
                                    ..insert(i - 1, row),
                                  live,
                                ),
                              ),
                              child: const Text('上移'),
                            ),
                          TextButton(
                            onPressed: () => run(
                              (live) => save([...rows]..removeAt(i), live),
                            ),
                            child: const Text('移除'),
                          ),
                          TextButton(
                            onPressed: () => export(row),
                            child: const Text('单项导出'),
                          ),
                          if (readers.isNotEmpty)
                            TextButton(
                              onPressed: () => setState(() {
                                chosen = row;
                                excerpt.text = row['text'];
                              }),
                              child: const Text('选入家庭精选'),
                            ),
                        ],
                      ),
                    ],
                    const Divider(),
                    const Text('家庭精选'),
                    if (board == null) const Text('请刷新精选核对权限'),
                    for (final r in board?.received ?? <RecapEntry>[])
                      ListTile(
                        title: Text(r.text),
                        subtitle: Text('${r.home} · ${r.artist}'),
                      ),
                    for (final r in board?.sent ?? <InterestCopy>[])
                      ListTile(
                        title: Text(r.text),
                        subtitle: Text(
                          '${r.reader.home} · ${r.reader.publicId}',
                        ),
                        trailing: TextButton(
                          onPressed: () => run((live) async {
                            await widget.repo.authenticatedOwner(
                              widget.owner,
                              (api, t) => api.revokeInterest(
                                ExcerptKey(ticket: r.ticket),
                                t,
                              ),
                            );
                            if (live()) await load(live);
                          }),
                          child: const Text('撤回副本'),
                        ),
                      ),
                  ] else if (chosen != null) ...[
                    const Text('只分享下方文字副本和你的署名。原文件不会发送，移除原件不会撤回副本。'),
                    if (preview == null) ...[
                      TextField(controller: excerpt, maxLength: 500),
                      for (final r in readers)
                        ListTile(
                          title: Text(r.nickname),
                          subtitle: Text('${r.home} · ${r.publicId}'),
                          onTap: () {
                            if (excerpt.text.trim().isNotEmpty) {
                              setState(
                                () => preview = InterestCopy(
                                  ticket: const Uuid().v4(),
                                  text: excerpt.text.trim(),
                                  reader: r,
                                ),
                              );
                            }
                          },
                        ),
                    ] else ...[
                      Text(preview!.text),
                      Text(
                        '${preview!.reader.home} · ${preview!.reader.nickname} · ${preview!.reader.publicId}',
                      ),
                      FilledButton(
                        onPressed: () => run((live) async {
                          final copy = preview!;
                          await widget.repo.authenticatedOwner(
                            widget.owner,
                            (api, t) => api.sendInterest(copy, t),
                          );
                          if (live()) await load(live);
                        }),
                        child: const Text('确认分享副本'),
                      ),
                    ],
                    TextButton(
                      onPressed: () => setState(() {
                        chosen = null;
                        preview = null;
                        excerpt.clear();
                      }),
                      child: const Text('取消分享'),
                    ),
                  ],
                ],
              ),
            ),
          ),
  );
}

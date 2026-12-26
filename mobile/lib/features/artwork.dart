import 'package:flutter/foundation.dart' show mapEquals;

import 'semester.dart';
import 'growth_movie.dart' show saveMovie;
import 'diary_store.dart' show clipChannel;

import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:file_selector/file_selector.dart';

import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../api/client.g.dart';
import 'identity/data/identity_repository.dart';

Future<XFile?> _pick() => openFile(
  acceptedTypeGroups: [
    const XTypeGroup(
      label: 'JPEG / PNG',
      extensions: ['png', 'jpg', 'jpeg'],
      uniformTypeIdentifiers: ['public.png', 'public.jpeg'],
    ),
  ],
);

class ArtworkLink extends StatelessWidget {
  const ArtworkLink(
    this.repo,
    this.owner, {
    super.key,
    this.pick = _pick,
    this.fromAlbum = false,
  });
  final IdentityRepository repo;
  final String owner;
  final bool fromAlbum;
  final Future<XFile?> Function() pick;
  @override
  Widget build(BuildContext context) => ListTile(
    leading: const Icon(Icons.palette),
    title: Text(fromAlbum ? '画作原件' : '作品集'),
    subtitle: Text(fromAlbum ? '查看作品集中的照片' : '保存一幅画'),
    onTap: () => Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) =>
            ArtworkPage(repo, owner, pick: pick, fromAlbum: fromAlbum),
      ),
    ),
  );
}

class ArtworkPage extends StatefulWidget {
  const ArtworkPage(
    this.repo,
    this.owner, {
    super.key,
    this.pick = _pick,
    this.fromAlbum = false,
  });
  final IdentityRepository repo;
  final String owner;
  final bool fromAlbum;
  final Future<XFile?> Function() pick;
  @override
  State<ArtworkPage> createState() => _State();
}

class _State extends State<ArtworkPage> with WidgetsBindingObserver {
  bool semester = false, preview = false, exporting = false, picking = false;
  String period = '', notice = '';
  final selected = <String>{};
  List<ArtworkItem> get candidates => rows
      .where((r) => r.authorizationRef == child && term(r.created) == period)
      .toList();
  List<ArtworkItem> get chosen =>
      candidates.where((r) => selected.contains(r.requestId)).toList();
  void cancel() {
    selected.clear();
    preview = false;
    notice = '';
  }

  void guard(int id) {
    if (!mounted || ended || !visible || epoch != id || !semester) {
      throw StateError('已失效');
    }
  }

  Future<void> review(bool save) async {
    if (exporting || writing && busy || chosen.isEmpty) return;
    final id = ++epoch;
    busy = false;
    final snapshot = chosen;
    setState(() {
      exporting = true;
      notice = '正在核对…';
    });
    Future<void> verify() async {
      guard(id);
      final data = await widget.repo
          .authenticatedOwner(widget.owner, (api, t) => api.artwork(t))
          .timeout(const Duration(seconds: 12));
      guard(id);
      if (await widget.repo.diaryOwner() != widget.owner) {
        throw StateError('换号');
      }
      guard(id);
      for (final r in snapshot) {
        if (!data.items.any(
          (a) =>
              a.requestId == r.requestId && mapEquals(a.toJson(), r.toJson()),
        )) {
          throw StateError('范围变化');
        }
      }
    }

    try {
      if (!save) {
        await verify();
        guard(id);
        setState(() {
          preview = true;
          notice = '';
        });
        return;
      }
      final saved = await saveMovie(
        choose: () async {
          guard(id);
          picking = true;
          try {
            final ok =
                await clipChannel.invokeMethod<bool>('pickStories') == true;
            // Android 可先返回文件夹结果，再通知应用恢复前台。
            for (int i = 0; mounted && !visible && !ended && i < 50; i++) {
              await Future<void>.delayed(const Duration(milliseconds: 50));
            }
            return ok;
          } finally {
            picking = false;
          }
        },
        check: verify,
        write: () async {
          final bytes = await portfolio(snapshot);
          await verify();
          guard(id);
          await clipChannel.invokeMethod<void>('writeStory', {
            'name': 'Copy.html',
            'bytes': bytes,
            'append': false,
          });
        },
        finish: (keep) => clipChannel.invokeMethod<void>('finishStories', keep),
      );
      guard(id);
      setState(() {
        cancel();
        notice = saved ? '已导出 Copy.html，未发送' : '已取消导出';
      });
    } catch (_) {
      if (mounted && epoch == id) {
        clear();
        message = '未完成，请联网核对权限和保存位置，或分批导出';
      }
    } finally {
      if (mounted) {
        setState(() {
          exporting = false;
        });
      }
    }
  }

  List<Widget> selection() => [
    if (notice.isNotEmpty) Text(notice),
    if (!preview) ...[
      const Text('按创作日期 · 春季 2–8 月，秋季 9 月至次年 1 月'),
      for (final c in children)
        ChoiceChip(
          label: Text('${c.childName} · ${c.familyName} · 孩子 ${c.childNumber}'),
          selected: child == c.authorizationRef,
          onSelected: (_) => setState(() {
            cancel();
            child = c.authorizationRef;
            period = '';
          }),
        ),
      Wrap(
        children: [
          for (final p
              in rows
                  .where((r) => r.authorizationRef == child)
                  .map((r) => term(r.created))
                  .toSet())
            ChoiceChip(
              label: Text(p),
              selected: p == period,
              onSelected: (_) => setState(() {
                cancel();
                period = p;
              }),
            ),
        ],
      ),
      const Text('只勾选孩子同意导出的画。不同意或不确定就保留原件。'),
      FilledButton(
        onPressed: chosen.isEmpty ? null : () => review(false),
        child: Text('预览已选 · ${chosen.length} 幅'),
      ),
    ] else ...[
      Text('导出预览 · ${chosen.length} 幅'),
      const Text('包含下列画面、署名、日期与原话。请检查画面中的隐私。保存后无法撤回。'),
      FilledButton(
        onPressed: () => review(true),
        child: const Text('选择文件夹并导出'),
      ),
    ],
    TextButton(
      onPressed: () => setState(() {
        if (!preview) {
          semester = false;
          reset();
        }
        cancel();
      }),
      child: Text(preview ? '取消预览' : '返回作品集'),
    ),
  ];

  List<ArtworkItem> rows = [];

  List<EnrollmentChild> children = [];
  final draft = TextEditingController();
  final date = TextEditingController(
    text: DateTime.now().toIso8601String().split('T').first,
  );
  String child = '', message = '正在核对…', request = const Uuid().v4();
  List<ArtView> received = [];
  ArtworkItem? picked;
  ArtReader? reader;
  void forgetChoice() {
    picked = null;
    reader = null;
  }

  Future<void> grant(ArtworkItem row, ArtReader? target) async {
    if (writing) return;
    setState(forgetChoice);
    await sync(
      ArtworkRequest(
        requestId: row.requestId,
        familyId: row.familyId,
        childRef: row.childRef,
        authorizationRef: row.authorizationRef,
        created: row.created,
        words: row.words,
        original: '',
        remove: false,
        action: target == null ? 'withdraw' : 'share',
        revision: row.revision,
        recipientRef: target?.ref ?? '',
      ),
    );
  }

  List<Widget> sharing(ArtworkItem row) {
    final target = reader;
    if (row.reader.isNotEmpty) {
      return [
        Text('仅分享给 ${row.reader}'),
        TextButton(
          onPressed: () => grant(row, null),
          child: const Text('撤回分享'),
        ),
      ];
    }
    if (picked?.requestId != row.requestId) {
      return [
        TextButton(
          onPressed: () => setState(() {
            confirm = null;
            picked = row;
            reader = null;
          }),
          child: const Text('请孩子挑选作品'),
        ),
      ];
    }
    return [
      const Text('愿意把这幅画和原话给谁看？'),
      TextButton(
        onPressed: () => setState(forgetChoice),
        child: const Text('孩子不愿分享，留在这里'),
      ),
      if (row.readers.isEmpty) const Text('还没有为这个孩子确认的长辈'),
      for (final r in row.readers)
        ChoiceChip(
          label: Text(r.name),
          selected: target?.ref == r.ref,
          onSelected: (value) => setState(() => reader = value ? r : null),
        ),
      if (target != null) ...[
        Text('预览 · 仅给 ${target.name} 看上面的画、原话和署名。请检查画面和文字里的隐私。撤回无法收回截图。'),
        FilledButton(
          onPressed: () => grant(row, target),
          child: const Text('孩子同意，分享这幅'),
        ),
      ],
    ];
  }

  String? image, confirm;
  bool album = false;
  int epoch = 0;
  bool writing = false;
  bool busy = false, visible = true, ended = false;
  late final Timer timer;
  @override
  void initState() {
    super.initState();
    album = widget.fromAlbum;
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(end);
    sync();
    timer = Timer.periodic(const Duration(seconds: 3), (_) {
      if (!exporting && !busy && visible && !ended && message.isEmpty) sync();
    });
  }

  void end() {
    ended = true;
    draft.clear();
    date.clear();
    image = null;
    clear();
  }

  void clear() {
    cancel();
    epoch++;
    setState(() {
      confirm = null;
      children = [];
      rows = [];
      received = [];
      forgetChoice();

      busy = false;
      message = ended ? '账号已变化，请返回' : '等待联网核对';
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    visible = state == AppLifecycleState.resumed;
    if (picking) return;
    clear();
    if (visible && !ended) sync();
  }

  @override
  void dispose() {
    timer.cancel();
    IdentityRepository.sessionRevision.removeListener(end);
    WidgetsBinding.instance.removeObserver(this);
    draft.dispose();
    date.dispose();
    super.dispose();
  }

  Future<void> sync([ArtworkRequest? change]) async {
    if ((busy && (change == null || writing)) || ended || !visible) return;
    writing = change != null;
    final id = ++epoch;
    busy = true;
    final session = IdentityRepository.sessionRevision.value;
    bool valid() =>
        mounted &&
        visible &&
        !ended &&
        epoch == id &&
        session == IdentityRepository.sessionRevision.value;
    try {
      final result = await widget.repo
          .authenticatedOwner(widget.owner, (api, t) async {
            if (!valid()) throw StateError('页面已失效');
            if (change != null &&
                (await widget.repo.diaryOwner() != widget.owner || !valid())) {
              throw StateError('账号已变化');
            }
            return change == null
                ? api.artwork(t)
                : api.changeArtwork(change, t);
          })
          .timeout(const Duration(seconds: 12));
      if (!valid()) return;
      setState(() {
        final prior = chosen;
        rows = result.items;
        received = result.received;
        final choice = picked;
        if (choice != null &&
            !rows.any(
              (r) =>
                  r.requestId == choice.requestId &&
                  r.revision == choice.revision &&
                  r.authorizationRef == choice.authorizationRef &&
                  (reader == null ||
                      r.readers.any(
                        (a) => a.ref == reader!.ref && a.name == reader!.name,
                      )),
            )) {
          forgetChoice();
        }
        if (semester &&
            (chosen.length != selected.length ||
                prior.any(
                  (a) => !chosen.any((b) => mapEquals(a.toJson(), b.toJson())),
                ))) {
          cancel();
        }
        children = result.children;
        if (!children.any((c) => c.authorizationRef == child) ||
            rows.any((r) => r.requestId == request)) {
          reset();
        }
        if (!rows.any((r) => r.requestId == confirm)) confirm = null;
        message = '';
      });
    } catch (_) {
      if (mounted && id == epoch) {
        setState(() {
          cancel();
          rows = [];
          received = [];
          forgetChoice();
          children = [];
          confirm = null;
          message = '暂时无法核对，请联网检查权限、日期和图片格式';
        });
      }
    } finally {
      if (id == epoch) {
        epoch++;
        busy = false;
      }
    }
  }

  void reset() {
    child = '';
    draft.clear();
    image = null;
    request = const Uuid().v4();
    date.text = DateTime.now().toIso8601String().split('T').first;
  }

  Future<void> choose({bool camera = false}) async {
    final before = request;
    try {
      final capture = camera
          ? await const MethodChannel('yangyang/reminders')
                .invokeMethod<Uint8List>('artworkCamera')
          : null;
      if (camera && capture == null) return;
      final file = capture == null
          ? await widget.pick()
          : XFile.fromData(capture, name: 'drawing.jpg');
      if (file == null) return;
      if (await file.length() > 4194304) throw const FormatException();
      final bytes = await file.readAsBytes();
      if (!mounted || ended || before != request) return;
      setState(() {
        image = base64Encode(bytes);
        request = const Uuid().v4();
      });
    } catch (_) {
      if (mounted && !ended) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              camera ? '拍照不可用，请检查相机权限或选择照片' : '请选择 4 MiB 以内的 JPEG 或 PNG',
            ),
          ),
        );
      }
    }
  }

  Future<void> save(EnrollmentChild c) async {
    final day = date.text.trim();
    if (DateTime.tryParse(day)?.toIso8601String().split('T').first != day) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('请检查创作日期')));
      return;
    }
    await sync(
      ArtworkRequest(
        requestId: request,
        familyId: c.familyId,
        childRef: c.childRef,
        authorizationRef: c.authorizationRef,
        created: day,
        words: draft.text,
        original: image!,
        remove: false,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(semester ? '回看一学期' : '保存一幅画')),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (exporting)
          const Text("正在核对…")
        else if (message.isNotEmpty) ...[
          Text(message),
          if (!ended) TextButton(onPressed: sync, child: const Text('重新核对')),
        ] else ...[
          if (semester)
            ...selection()
          else ...[
            if (!album && children.isNotEmpty)
              OutlinedButton(
                onPressed: () => setState(() {
                  reset();
                  confirm = null;
                  forgetChoice();
                  semester = true;
                  period = '';
                }),
                child: const Text('回看一学期'),
              ),
            Row(
              children: [
                for (final mode in [false, true])
                  Expanded(
                    child: ChoiceChip(
                      label: Text(mode ? '照片相册' : '作品集'),
                      selected: album == mode,
                      onSelected: (_) => setState(() {
                        forgetChoice();
                        album = mode;
                        confirm = null;
                      }),
                    ),
                  ),
              ],
            ),
            if (!album && children.isNotEmpty) ...[
              const Text('谁画的？拍好后选择照片，记录人使用当前账号。仅自己可见，接送人无权查看。原件可能包含拍摄位置。'),
              for (final c in children) ...[
                ListTile(
                  title: Text(
                    '${c.childName} · ${c.familyName} · 孩子 ${c.childNumber}',
                  ),
                  selected: child == c.authorizationRef,
                  onTap: () => setState(() {
                    if (child != c.authorizationRef) {
                      reset();
                      child = c.authorizationRef;
                    }
                  }),
                ),
                if (child == c.authorizationRef) ...[
                  OutlinedButton(
                    onPressed: () => choose(camera: true),
                    child: const Text('拍照'),
                  ),
                  OutlinedButton(
                    onPressed: () => choose(),
                    child: Text(
                      image == null
                          ? '选择照片 · JPEG 或 PNG，最多 4 MiB'
                          : '已选照片 · 重新选择',
                    ),
                  ),
                  TextField(
                    controller: date,
                    decoration: const InputDecoration(
                      labelText: '创作日期 YYYY-MM-DD',
                    ),
                  ),
                  TextField(
                    controller: draft,
                    maxLength: 500,
                    decoration: const InputDecoration(labelText: '孩子原话（可选）'),
                  ),
                  FilledButton(
                    onPressed: image == null ? null : () => save(c),
                    child: const Text('保存这幅画'),
                  ),
                ],
              ],
            ],
          ],
          if (!semester && !album)
            for (final view in received)
              Card(
                child: Column(
                  children: [
                    const Text('家人分享的画'),
                    SizedBox(height: 210, child: _Proof(view.preview)),
                    Text('创作者 ${view.artist} · 记录人 ${view.recorder}'),
                    if (view.words.isNotEmpty) Text('「${view.words}」'),
                  ],
                ),
              ),
          if ((semester ? candidates : rows).isEmpty &&
              (semester || album || received.isEmpty))
            const Center(child: Text('暂无作品')),
          for (final row in semester ? (preview ? chosen : candidates) : rows)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  children: [
                    SizedBox(
                      height: 210,
                      child: _Proof(
                        !semester &&
                                !album &&
                                picked?.requestId == row.requestId
                            ? row.preview
                            : row.original,
                      ),
                    ),
                    Text('创作者 ${row.artist} · 记录人 ${row.recorder}'),
                    Text('创作日期 ${row.created}'),
                    if (!album && row.words.isNotEmpty) Text('「${row.words}」'),
                    if (album) Text('原件编号 ${row.requestId}'),
                    if (!semester && !album && confirm == null) ...sharing(row),
                    if (semester) ...[
                      if (!preview)
                        CheckboxListTile(
                          title: const Text('孩子同意导出这幅'),
                          value: selected.contains(row.requestId),
                          onChanged: (v) => setState(() {
                            notice = '';
                            if (v == true) {
                              selected.add(row.requestId);
                            } else {
                              selected.remove(row.requestId);
                            }
                          }),
                        ),
                    ] else if (confirm == row.requestId) ...[
                      const Text('作品集与照片相册会撤回分享并同时移除这份原件和原话，无法恢复。'),
                      TextButton(
                        onPressed: () => setState(() => confirm = null),
                        child: const Text('取消'),
                      ),
                      FilledButton(
                        onPressed: () => sync(
                          ArtworkRequest(
                            requestId: row.requestId,
                            familyId: row.familyId,
                            childRef: row.childRef,
                            authorizationRef: row.authorizationRef,
                            created: '',
                            words: '',
                            original: '',
                            remove: true,
                          ),
                        ),
                        child: const Text('同时删除'),
                      ),
                    ] else
                      TextButton(
                        onPressed: () => setState(() {
                          forgetChoice();
                          confirm = row.requestId;
                        }),
                        child: const Text('删除原件'),
                      ),
                  ],
                ),
              ),
            ),
        ],
      ],
    ),
  );
}

// 私密画作不进入 Flutter 全局图片缓存。
class _Proof extends StatefulWidget {
  const _Proof(this.value);
  final String value;
  @override
  State<_Proof> createState() => _ProofState();
}

class _ProofState extends State<_Proof> {
  ui.Image? decoded;
  bool failed = false;
  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void didUpdateWidget(_Proof old) {
    super.didUpdateWidget(old);
    if (old.value != widget.value) {
      decoded?.dispose();
      decoded = null;
      failed = false;
      load();
    }
  }

  Future<void> load() async {
    final value = widget.value;
    try {
      final codec = await ui.instantiateImageCodec(base64Decode(value));
      try {
        final frame = await codec.getNextFrame();
        if (!mounted || widget.value != value) {
          frame.image.dispose();
          return;
        }
        setState(() => decoded = frame.image);
      } finally {
        codec.dispose();
      }
    } catch (_) {
      if (mounted && value == widget.value) setState(() => failed = true);
    }
  }

  @override
  void dispose() {
    decoded?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => decoded == null
      ? Text(failed ? '图片无法读取' : '读取画作…')
      : InteractiveViewer(
          child: RawImage(image: decoded, fit: BoxFit.contain),
        );
}

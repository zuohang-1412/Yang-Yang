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
  List<ArtworkItem> rows = [];

  List<EnrollmentChild> children = [];
  final draft = TextEditingController();
  final date = TextEditingController(
    text: DateTime.now().toIso8601String().split('T').first,
  );
  String child = '', message = '正在核对…', request = const Uuid().v4();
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
      if (!busy && visible && !ended && message.isEmpty) sync();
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
    epoch++;
    setState(() {
      confirm = null;
      children = [];
      rows = [];

      busy = false;
      message = ended ? '账号已变化，请返回' : '等待联网核对';
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    visible = state == AppLifecycleState.resumed;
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
        rows = result.items;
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
          rows = [];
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
    appBar: AppBar(title: const Text('保存一幅画')),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (message.isNotEmpty) ...[
          Text(message),
          if (!ended) TextButton(onPressed: sync, child: const Text('重新核对')),
        ] else ...[
          Row(
            children: [
              for (final mode in [false, true])
                Expanded(
                  child: ChoiceChip(
                    label: Text(mode ? '照片相册' : '作品集'),
                    selected: album == mode,
                    onSelected: (_) => setState(() {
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
          if (rows.isEmpty) const Center(child: Text('暂无作品')),
          for (final row in rows)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  children: [
                    SizedBox(height: 210, child: _Proof(row.original)),
                    Text('创作者 ${row.artist} · 记录人 ${row.recorder}'),
                    Text('创作日期 ${row.created}'),
                    if (!album && row.words.isNotEmpty) Text('「${row.words}」'),
                    if (album) Text('原件编号 ${row.requestId}'),
                    if (confirm == row.requestId) ...[
                      const Text('作品集与照片相册会同时移除这份原件和原话，无法恢复。'),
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
                        onPressed: () =>
                            setState(() => confirm = row.requestId),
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

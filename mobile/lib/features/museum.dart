import 'dart:async';
import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../api/client.g.dart';
import 'identity/data/identity_repository.dart';

Future<XFile?> Function()? museumPicker;

class MuseumButton extends StatelessWidget {
  const MuseumButton(this.family, {super.key});
  final String family;
  @override
  Widget build(BuildContext context) => TextButton.icon(
    icon: const Icon(Icons.account_tree_outlined),
    label: const Text('家族记忆馆'),
    onPressed: () => Navigator.push(
      context,
      MaterialPageRoute<void>(builder: (_) => _Museum(family)),
    ),
  );
}

class _Museum extends ConsumerStatefulWidget {
  const _Museum(this.family);
  final String family;
  @override
  ConsumerState<_Museum> createState() => _Page();
}

class _Page extends ConsumerState<_Museum> with WidgetsBindingObserver {
  final revision = IdentityRepository.sessionRevision.value;
  final scope = IdentityRepository.receiptScope.value;
  final title = TextEditingController(),
      day = TextEditingController(),
      story = TextEditingController();
  late final repo = ref.read(identityProvider);
  MuseumBoard? _board;
  MemoryImage? image;
  String? deleting;
  MuseumBoard? get board => _board;
  set board(MuseumBoard? value) {
    if (value?.photo != _board?.photo) {
      image?.evict();
      image = value == null || value.photo.isEmpty
          ? null
          : MemoryImage(base64Decode(value.photo));
    }
    if (value == null) deleting = null;
    _board = value;
  }

  MuseumItem? detail;
  String mode = 'list', note = '', photo = '', draft = const Uuid().v4();
  bool busy = false;
  Timer? timer;
  int epoch = 0;
  bool get active =>
      mounted &&
      revision == IdentityRepository.sessionRevision.value &&
      scope == IdentityRepository.receiptScope.value &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(lock);
    IdentityRepository.receiptScope.addListener(lock);
    load();
  }

  void clear() {
    title.clear();
    day.clear();
    story.clear();
    photo = '';
    draft = const Uuid().v4();
  }

  void lock() {
    epoch++;
    timer?.cancel();
    clear();
    setState(() {
      board = null;
      detail = null;
      busy = false;
      note = '请重新核对身份与授权';
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!active) {
      lock();
    } else {
      load();
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    board = null;
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(lock);
    IdentityRepository.receiptScope.removeListener(lock);
    title.dispose();
    story.dispose();
    day.dispose();
    super.dispose();
  }

  Future<void> pick() async {
    final id = revision;
    try {
      final file =
          await (museumPicker?.call() ??
              openFile(
                acceptedTypeGroups: [
                  const XTypeGroup(
                    label: '照片',
                    extensions: ['jpg', 'jpeg', 'png', 'webp'],
                  ),
                ],
              ));
      if (file == null ||
          !active ||
          id != IdentityRepository.sessionRevision.value) {
        return;
      }
      if (await file.length() > 4194304) throw StateError('size');
      final data = base64Encode(await file.readAsBytes());
      if (active && mode == 'manage') setState(() => photo = data);
    } catch (_) {
      if (active) setState(() => note = '请选择 4 MB 以内的照片');
    }
  }

  Future<void> load([
    String? action,
    MuseumItem? item,
    MuseumPeer? peer,
  ]) async {
    if (!active) return;
    timer?.cancel();
    final seq = ++epoch;
    final op =
        action ??
        (detail == null
            ? mode
            : mode == 'list'
            ? 'detail'
            : 'read');
    final row = item ?? detail;
    final create = op == 'create';
    final request = MuseumRequest(
      family: widget.family,
      action: op,
      ref: create ? draft : row?.ref ?? '',
      version: row?.version ?? 0,
      peer: peer?.ref ?? '',
      expected: peer?.name ?? '',
      title: create ? title.text : '',
      day: create ? day.text : '',
      story: create ? story.text : '',
      photo: create ? photo : '',
    );
    setState(() {
      busy = true;
      note = '';
      if (action != null) board = null;
    });
    try {
      final result = await repo
          .authenticated((a, t) => a.museum(request, t))
          .timeout(const Duration(seconds: 3));
      if (!active || seq != epoch) return;
      setState(() {
        if (create) clear();
        board = result;
        busy = false;
        detail = op == 'detail' || op == 'read' ? result.items.single : null;
      });
      timer = Timer(const Duration(seconds: 4), load);
    } catch (_) {
      if (!active || seq != epoch) return;
      setState(() {
        busy = false;
        detail = null;
        board = null;
        note = '请联网重新核对权限、日期和内容';
      });
    }
  }

  Widget button(String label, VoidCallback fn) =>
      TextButton(onPressed: busy ? null : fn, child: Text(label));
  Widget tab(String key, String label) => button(label, () {
    if (mode != key) clear();
    mode = key;
    detail = null;
    load(key);
  });
  Widget row(MuseumItem i) => ListTile(
    title: Text(i.title),
    subtitle: Text('${i.day} · ${i.path}'),
    onTap: busy ? null : () => load(mode == 'list' ? 'detail' : 'read', i),
  );
  Widget controls(MuseumItem i, MuseumPeer p) {
    Widget act(String label, String op) => button(label, () => load(op, i, p));
    return Column(
      children: [
        Text(p.name),
        Wrap(
          children: [
            if (p.state == '')
              act('分享原记录', 'share')
            else ...[
              if (p.state == 'shared')
                act('授权展示关系、故事和照片', 'display')
              else ...[
                if (p.state == 'shown')
                  act('加入大事记', 'include')
                else
                  act('移出大事记', 'remove'),
                act('撤销展示', 'hide'),
              ],
              act('撤回原分享', 'revoke'),
            ],
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final b = board;
    final items = b?.items ?? <MuseumItem>[];
    return Scaffold(
      appBar: AppBar(title: const Text('家族记忆馆')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              children: [
                tab('list', '关系树与大事记'),
                tab('inbox', '收到的原分享'),
                tab('manage', '管理我的故事'),
              ],
            ),
            if (note.isNotEmpty) ...[
              Text(note),
              button('重新核对', () => load(mode)),
            ],
            if (b != null)
              if (detail != null) ...[
                button('返回列表', () => load(mode)),
                Text(items.single.title),
                Text(items.single.path),
                Text(b.story),
                if (image != null)
                  Image(image: image!, height: 220, excludeFromSemantics: true),
              ] else if (mode == 'manage') ...[
                const Text('仅保存自己的故事和单人照片。分享后对方可读原记录，另行授权才展示关系和作品。撤回原分享会一并撤展。'),
                TextField(
                  controller: day,
                  decoration: const InputDecoration(
                    labelText: '发生日期 YYYY-MM-DD',
                  ),
                ),
                TextField(
                  controller: title,
                  maxLength: 60,
                  decoration: const InputDecoration(labelText: '故事标题'),
                ),
                TextField(
                  controller: story,
                  maxLength: 2000,
                  maxLines: 3,
                  decoration: const InputDecoration(labelText: '年轻时的故事'),
                ),
                button(
                  photo.isEmpty ? '选择照片' : '移除照片',
                  () => photo.isEmpty ? pick() : setState(() => photo = ''),
                ),
                button('保存本人原作', () => load('create')),
                for (final i in items)
                  Card(
                    child: Column(
                      children: [
                        Text(i.title),
                        Text(i.day),
                        if (i.grants.isEmpty) const Text('暂时没有可分享的已确认亲属'),
                        for (final p in i.grants) controls(i, p),
                        if (deleting == i.ref) ...[
                          const Text('删除后无法恢复，所有接收人将停止访问。'),
                          button('确认删除并撤回全部分享', () => load('delete', i)),
                          button(
                            '保留原记录',
                            () => setState(() => deleting = null),
                          ),
                        ] else
                          button(
                            '删除原记录',
                            () => setState(() => deleting = i.ref),
                          ),
                      ],
                    ),
                  ),
              ] else if (mode == 'inbox') ...[
                if (items.isEmpty) const Text('暂无原分享'),
                for (final i in items) row(i),
              ] else ...[
                if (items.isEmpty)
                  const Text('暂无获准展示的故事')
                else ...[
                  const Text(
                    '我',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                  ),
                  for (final path in items.map((i) => i.path).toSet()) ...[
                    Text(
                      '└─ $path',
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    for (final i in items.where((i) => i.path == path)) row(i),
                  ],
                  if (items.any((i) => i.event)) ...[
                    const Divider(),
                    const Text(
                      '家庭大事记',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    for (final i in items.where((i) => i.event)) row(i),
                  ],
                ],
              ],
          ],
        ),
      ),
    );
  }
}

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'archive_marks.dart';
import 'diary_store.dart';
import 'identity/data/identity_repository.dart';
import 'media_groups.dart';

class MediaReview extends StatefulWidget {
  const MediaReview(this.owner, this.repo, {super.key});
  final String owner;
  final IdentityRepository repo;
  @override
  State<MediaReview> createState() => _MediaReviewState();
}

class _MediaReviewState extends State<MediaReview> with WidgetsBindingObserver {
  final revision = IdentityRepository.sessionRevision.value;
  final selected = <int, Set<String>>{};
  final confirmed = <int>{};
  MediaReport? report;
  String message = '正在核对本人记录…';
  int epoch = 0;
  bool foreground = true, busy = false;
  late final Timer timer;
  bool get active =>
      mounted &&
      foreground &&
      revision == IdentityRepository.sessionRevision.value;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(clear);
    timer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (active && report != null && !busy) load(checkOnly: true);
    });
    load();
  }

  void releasePreviews() {
    for (final group in report?.groups ?? <MediaGroup>[]) {
      for (final item in group.items) {
        if (item.preview != null) unawaited(MemoryImage(item.preview!).evict());
      }
    }
  }

  void clear() {
    releasePreviews();
    epoch++;
    busy = false;
    setState(() {
      report = null;
      selected.clear();
      confirmed.clear();
      message = '请重新核对账号和权限';
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    clear();
    if (active) load();
  }

  @override
  void dispose() {
    releasePreviews();
    timer.cancel();
    IdentityRepository.sessionRevision.removeListener(clear);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Set<String> hidden = {};
  Future<void> load({bool checkOnly = false}) async {
    if (!active || busy) return;
    if (!checkOnly) clear();
    final turn = ++epoch;
    bool valid() => active && turn == epoch;
    setState(() {
      busy = true;
      message = '正在核对本人记录…';
    });
    try {
      final marks = ArchiveMarks(widget.owner);
      Future<Set<String>> verify() async {
        if (!valid() || await widget.repo.diaryOwner() != widget.owner) {
          throw StateError('session');
        }
        await marks.sync(widget.repo);
        await marks.load();
        return {...marks.local, ...marks.remote};
      }

      final before = await verify();
      if (!valid()) return;
      if (checkOnly &&
          hidden.length == before.length &&
          hidden.containsAll(before)) {
        return;
      }
      if (checkOnly) {
        clear();
        await load();
        return;
      }
      final result = await scanMedia(widget.owner, marks, valid);
      final after = await verify();
      if (!valid()) return;
      if (before.length != after.length || !before.containsAll(after)) {
        throw StateError('changed');
      }
      setState(() {
        report = result;
        hidden = after;
      });
    } catch (_) {
      if (valid()) {
        clear();
        setState(() => message = '无法核对权限，请联网后重试');
      }
    } finally {
      if (valid()) setState(() => busy = false);
    }
  }

  Widget group(int i, MediaGroup group) {
    final choices = selected.putIfAbsent(i, () => {});
    final type = group.items.first.photo ? '照片' : '视频';
    return Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(
              group.similar
                  ? '相似照片 · 仅供对照'
                  : '完全重复$type · ${group.items.length} 处引用',
            ),
          ),
          for (final f in group.items)
            CheckboxListTile(
              secondary: f.preview == null
                  ? const Icon(Icons.movie_outlined)
                  : Image.memory(
                      f.preview!,
                      width: 60,
                      height: 60,
                      fit: BoxFit.contain,
                    ),
              title: Text(f.location),
              subtitle: Text(
                '${f.size} 字节 · ${f.backup ? "已选备份" : "未选备份"} · 异机未核验',
              ),
              value: choices.contains(f.id),
              onChanged: (v) => setState(() {
                confirmed.remove(i);
                if (v == true) {
                  choices.add(f.id);
                } else {
                  choices.remove(f.id);
                }
              }),
            ),
          Wrap(
            children: [
              TextButton(
                onPressed: choices.isEmpty
                    ? null
                    : () => setState(() => confirmed.add(i)),
                child: Text(
                  confirmed.contains(i)
                      ? '已核对 ${choices.length} 项，保留全部'
                      : '确认核对',
                ),
              ),
              TextButton(
                onPressed: () => setState(() {
                  choices.clear();
                  confirmed.remove(i);
                }),
                child: const Text('取消勾选'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final data = report;
    return Scaffold(
      appBar: AppBar(
        title: const Text('重复与相似影像'),
        actions: [
          IconButton(
            tooltip: '重新扫描',
            onPressed: active && !busy ? () => load() : null,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(12),
          children: [
            const Text('仅核对本机本人可见的私人记录。勾选只用于本次对照，不合并、不删除。引用数不代表异机副本数。'),
            if (data == null)
              Text(message)
            else ...[
              Text('共 ${data.groups.length} 组 · 缺失或损坏 ${data.missing} 件'),
              for (final (i, g) in data.groups.indexed) group(i, g),
            ],
          ],
        ),
      ),
    );
  }
}

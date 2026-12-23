import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'archive_marks.dart';
import 'diary_store.dart';
import 'identity/data/identity_repository.dart';
import 'media_groups.dart';

class MediaReview extends StatefulWidget {
  const MediaReview(this.owner, this.repo, {super.key, this.archive = false});
  final bool archive;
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
      preview = null;
      ignored.clear();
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
      final result = await scanMedia(
        widget.owner,
        marks,
        valid,
        archive: widget.archive,
      );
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

  bool idleOnly = false;
  String filter = '全部';
  bool ascending = false;
  ArchiveFile? preview;
  final ignored = <ArchiveFile>{};
  Future<void> accept(ArchiveFile file) async {
    final first = file.refs.first;
    await load();
    if (!active) return;
    for (final next in report?.files ?? <ArchiveFile>[]) {
      final f = next.refs.first;
      if (f.photo == first.photo &&
          f.hash == first.hash &&
          next.size == file.size &&
          next.idle(DateTime.now()) &&
          next.refs.length == file.refs.length &&
          next.refs.every(
            (r) => file.refs.any(
              (old) => old.id == r.id && old.backup == r.backup,
            ),
          )) {
        setState(() => preview = next);
        return;
      }
    }
  }

  List<Widget> inventory(MediaReport data) {
    final now = DateTime.now();
    final files = (ascending ? data.files.reversed : data.files)
        .where(
          (e) =>
              (!idleOnly || e.idle(now)) &&
              (filter == '全部' || e.type == filter),
        )
        .toList();
    final plan = preview;
    if (plan != null) {
      return [
        const Text('迁移预览'),
        Text('${plan.type} · ${plan.refs.length} 处引用'),
        for (final r in plan.refs) Text(r.location),
        const Text('本机 → 另一台受信设备（待选择、待核验）'),
        Text('核验并移除本机原件后预计最多释放 ${plan.size} 字节'),
        const Text('异机未核验 · 当前释放 0 字节。未移动原件，未改引用。'),
        TextButton(
          onPressed: () => setState(() => preview = null),
          child: const Text('返回清单'),
        ),
      ];
    }
    return [
      Wrap(
        spacing: 6,
        children: [
          ChoiceChip(
            label: const Text('大文件排行'),
            selected: !idleOnly,
            onSelected: (_) => setState(() => idleOnly = false),
          ),
          ChoiceChip(
            label: const Text('低频建议'),
            selected: idleOnly,
            onSelected: (_) => setState(() => idleOnly = true),
          ),
        ],
      ),
      Wrap(
        spacing: 6,
        children: [
          for (final label in ['全部', '照片', '视频'])
            ChoiceChip(
              label: Text(label),
              selected: filter == label,
              onSelected: (_) => setState(() => filter = label),
            ),
          TextButton(
            onPressed: () => setState(() => ascending = !ascending),
            child: Text(ascending ? '从小到大' : '从大到小'),
          ),
        ],
      ),
      Text('共 ${files.length} 项 · 全部缺失或损坏 ${data.missing} 件'),
      for (final file in files)
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${file.type} · ${file.size} 字节 · ${file.refs.length} 处引用',
                ),
                for (final r in file.refs)
                  Text('${r.location} · ${r.backup ? "已选备份" : "未选备份"}'),
                const Text('异机未核验'),
                Text(
                  file.last == null
                      ? '访问历史未知'
                      : '最近查看 ${file.last!.toLocal().toString().split(" ").first}',
                ),
                if (ignored.contains(file))
                  const Text('本次已忽略，原件保留')
                else if (idleOnly && file.idle(now)) ...[
                  Text('建议归档到另一台受信设备 · 核验并移除后预计最多释放 ${file.size} 字节'),
                  Wrap(
                    children: [
                      TextButton(
                        onPressed: busy
                            ? null
                            : () => setState(() => ignored.add(file)),
                        child: const Text('忽略'),
                      ),
                      TextButton(
                        onPressed: busy ? null : () => accept(file),
                        child: const Text('接受并预览'),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
    ];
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
        title: Text(widget.archive ? '大文件与低频资料' : '重复与相似影像'),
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
            if (widget.archive)
              const Text(
                '仅本人可见的本机影像。按主动查看记录判断，所有引用均至少 90 天未打开才建议归档。记录日期不算访问。相同内容只估算一次。',
              )
            else
              const Text('仅核对本机本人可见的私人记录。勾选只用于本次对照，不合并、不删除。引用数不代表异机副本数。'),
            if (data == null)
              Text(message)
            else if (widget.archive)
              ...inventory(data)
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

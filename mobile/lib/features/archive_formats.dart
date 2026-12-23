import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'archive_marks.dart';
import 'diary_store.dart';
import 'identity/data/identity_repository.dart';

enum ArchiveFormat {
  originals('原始影像'),
  diary('日记'),
  pdf('PDF 回忆录'),
  data('结构化数据');

  const ArchiveFormat(this.label);
  final String label;
  bool accepts(ArchiveKind kind) => switch (this) {
    originals => kind == ArchiveKind.photo || kind == ArchiveKind.video,
    diary => kind == ArchiveKind.diary,
    pdf => kind != ArchiveKind.video,
    data => true,
  };
}

class ArchiveFormats extends StatefulWidget {
  const ArchiveFormats(this.owner, this.repo, {super.key});
  final String owner;
  final IdentityRepository repo;
  @override
  State<ArchiveFormats> createState() => _FormatsState();
}

class _FormatsState extends State<ArchiveFormats> with WidgetsBindingObserver {
  final revision = IdentityRepository.sessionRevision.value;
  late final Timer timer;
  List<ArchiveEntry> items = [];
  ArchiveFormat format = ArchiveFormat.diary;
  final excluded = <String>{};
  String? cover;
  String message = '正在核对…';
  bool verified = false, busy = false, paused = false;
  int generation = 0;
  bool get active =>
      mounted &&
      !paused &&
      revision == IdentityRepository.sessionRevision.value;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(clear);
    timer = Timer.periodic(const Duration(seconds: 10), (_) => refresh());
    refresh();
  }

  void clear() {
    generation++;
    setState(() {
      busy = false;
      items = [];
      verified = false;
      cover = null;
      message = '请重新核对';
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    paused = state != AppLifecycleState.resumed;
    clear();
    if (active) refresh();
  }

  @override
  void dispose() {
    timer.cancel();
    IdentityRepository.sessionRevision.removeListener(clear);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> refresh() async {
    if (!active || busy) return;
    final visit = ++generation;
    bool valid() => active && visit == generation;
    final owner = widget.owner, repo = widget.repo;
    setState(() {
      busy = true;
    });
    try {
      if (await repo.diaryOwner() != owner) throw StateError('session');
      final marks = ArchiveMarks(owner);
      await marks.load();
      await marks.sync(repo);
      if (!valid()) return;
      final local = await archiveSources(owner, marks, valid);
      final board = await repo.authenticated((api, t) => api.archiveTexts(t));
      if (board.owner != owner || await repo.diaryOwner() != owner) {
        throw StateError('owner');
      }
      await marks.load();
      if (!valid()) return;
      setState(() {
        verified = true;
        items = [
          for (final e in local)
            if (!marks.contains(e.id.split('/').first)) e,
          for (final gift in board.texts)
            (
              id: 'gift/${gift.copyId}',
              label: '${gift.title} · ${gift.byline}',
              kind: ArchiveKind.gift,
              missing: gift.missing,
            ),
        ];
        if (!items.any((e) => e.id == cover && !e.missing)) cover = null;
        message = '只列已获导出权的素材。查看、下载和转交各需单独授权。';
        busy = false;
      });
    } catch (_) {
      if (valid()) {
        clear();
        setState(() {
          message = '未能联网核对，请重连后刷新';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final rows = items.where((e) => format.accepts(e.kind)).toList();
    final count = rows
        .where((e) => !e.missing && !excluded.contains(e.id))
        .length;
    final missing = rows.where((e) => e.missing).length;
    return Scaffold(
      appBar: AppBar(
        title: const Text('选择档案导出格式'),
        actions: [
          IconButton(
            tooltip: '刷新资格',
            onPressed: busy
                ? null
                : () {
                    clear();
                    refresh();
                  },
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Wrap(
              spacing: 8,
              children: [
                for (final f in ArchiveFormat.values)
                  ChoiceChip(
                    label: Text(f.label),
                    selected: f == format,
                    onSelected: (_) => setState(() {
                      format = f;
                      cover = null;
                    }),
                  ),
              ],
            ),
            Text(message),
            if (busy) const LinearProgressIndicator(),
            if (active && !busy && verified) ...[
              Text(
                '已选实有 $count 件 · 缺件 $missing 件',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              if (format == ArchiveFormat.pdf)
                Text(cover == null ? '纯文字封面' : '已选照片封面'),
              if (format == ArchiveFormat.data)
                const Text('JSON 记录与影像索引，按来源计件'),
              if (rows.isEmpty) const Text('没有符合条件的素材'),
              for (final e in rows)
                if (e.missing)
                  ListTile(
                    title: Text(e.label),
                    subtitle: const Text('缺件 · 补齐原件后刷新'),
                  )
                else ...[
                  CheckboxListTile(
                    value: !excluded.contains(e.id),
                    title: Text(e.label),
                    onChanged: (v) => setState(() {
                      if (v == true) {
                        excluded.remove(e.id);
                      } else {
                        excluded.add(e.id);
                        if (cover == e.id) cover = null;
                      }
                    }),
                  ),
                  if (format == ArchiveFormat.pdf &&
                      e.kind == ArchiveKind.photo &&
                      !excluded.contains(e.id))
                    TextButton(
                      onPressed: () =>
                          setState(() => cover = cover == e.id ? null : e.id),
                      child: Text(cover == e.id ? '取消封面' : '用作封面'),
                    ),
                ],
            ],
          ],
        ),
      ),
    );
  }
}

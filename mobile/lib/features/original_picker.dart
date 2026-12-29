part of 'archive_formats.dart';

class _OriginalPicker extends StatefulWidget {
  const _OriginalPicker(this.owner, this.repo);
  final String owner;
  final IdentityRepository repo;
  @override
  State<_OriginalPicker> createState() => _PickerState();
}

class _PickerState extends State<_OriginalPicker> with WidgetsBindingObserver {
  final revision = IdentityRepository.sessionRevision.value;
  int epoch = 0;
  bool busy = false;
  String message = '', month = '', who = '', theme = '';
  final notes = <String, MediaNote>{};
  final selected = <String>{};
  List<ArchiveEntry> rows = [];
  final candidates = <String, String>{};
  Map<String, Uint8List> pictures = {};
  bool get active =>
      mounted && IdentityRepository.sessionRevision.value == revision;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(reset);
    run(false);
  }

  void reset() {
    epoch++;
    setState(() {
      rows = [];
      pictures = {};
      candidates.clear();
      selected.clear();
      notes.clear();
      busy = false;
      month = who = theme = '';
      message = '已停止，请联网重新核对';
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) reset();
  }

  @override
  void dispose() {
    IdentityRepository.sessionRevision.removeListener(reset);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> run(bool export, {String? video}) async {
    if (!active || busy) return;
    final token = ++epoch;
    bool valid() => active && epoch == token;
    final owner = widget.owner, repo = widget.repo;
    setState(() {
      busy = true;
      message = '正在核对原件与授权…';
    });
    Future<void> guard() async {
      if (!valid() ||
          await repo.diaryOwner() != owner ||
          await vault.read(
                key: '${IdentityRepository.sessionKey}.scope.$owner.个人',
              ) !=
              '1' ||
          !valid()) {
        throw StateError('scope');
      }
    }

    Future<List<ArchiveEntry>> scan(
      Map<String, Uint8List> data,
      Set<String> ids,
    ) async {
      await guard();
      final marks = ArchiveMarks(owner);
      await marks.load();
      await marks.sync(repo);
      await guard();
      final list = await archiveSources(
        owner,
        marks,
        valid,
        selected: ids,
        media: data,
      );
      await marks.load();
      await guard();
      return list
          .where(
            (e) =>
                ArchiveFormat.originals.accepts(e.kind) &&
                !marks.contains(e.id.split('/').first),
          )
          .toList();
    }

    try {
      await archiveRecovery;
      final data = <String, Uint8List>{};
      final fresh = await scan(data, export ? selected : {?video});
      if (!valid()) return;
      if (!export) {
        if (video != null) {
          if (!listEquals(rows, fresh)) throw StateError('changed');
          if (!mounted) return;
          await showSharedClip(context, data[video]!, active: valid);
          if (valid()) {
            setState(() {
              busy = false;
              message = '请核对视频与配对';
            });
          }
          return;
        }
        final marks = ArchiveMarks(owner);
        await marks.load();
        final refs = <MediaRef>[];
        final report = await scanMedia(
          owner,
          marks,
          valid,
          eligible: {
            for (final e in fresh)
              if (!e.missing) e.id,
          },
          collected: refs,
        );
        if (!listEquals(fresh, await scan({}, {}))) throw StateError('changed');
        if (!valid()) return;
        setState(() {
          rows = fresh;
          pictures = {
            for (final r in refs)
              if (r.preview != null) '${r.id}/photo': r.preview!,
          };
          candidates.clear();
          for (final (i, g) in report.groups.indexed) {
            for (final r in g.items) {
              candidates['${r.id}/${r.photo ? 'photo' : 'video'}'] =
                  '${g.similar ? '相似' : '重复'}候选 ${i + 1} · 请对照';
            }
          }
          for (final e in rows) {
            notes[e.id] = MediaNote(day: e.date);
          }
          busy = false;
          message = '请逐件核对相似影像，勾选要带走的文件。不会删除原件。';
        });
        return;
      }
      if (!listEquals(rows, fresh)) throw StateError('changed');
      final chosen = {
        for (final e in rows)
          if (selected.contains(e.id)) e.id: notes[e.id]!,
      };
      for (final n in notes.values) {
        if (n.pair.isNotEmpty &&
            chosen.values.any((v) => v.pair == n.pair) &&
            !chosen.containsValue(n)) {
          throw const FormatException();
        }
      }
      final bytes = packOriginals(chosen, data);
      final dir = await (await getTemporaryDirectory()).createTemp(
        'yy-export-',
      );
      try {
        final file = await File(
          '${dir.path}/originals-${const Uuid().v4()}.zip',
        ).writeAsBytes(bytes, flush: true);
        if (!listEquals(bytes, await file.readAsBytes()) ||
            !listEquals(rows, await scan({}, {})) ||
            !valid()) {
          throw StateError('changed');
        }
        if (archiveDelivery != null) {
          await archiveDelivery!(file);
        } else {
          if (!mounted) return;
          final box = context.findRenderObject() as RenderBox;
          await shareArchive(
            file,
            () => SharePlus.instance.share(
              ShareParams(
                files: [XFile(file.path)],
                sharePositionOrigin: box.localToGlobal(Offset.zero) & box.size,
              ),
            ),
          );
        }
      } finally {
        await dir.delete(recursive: true);
      }
      if (valid()) {
        setState(() {
          busy = false;
          message = '已交给系统，请到电脑核对清单';
        });
      }
    } on RangeError {
      if (valid()) {
        setState(() {
          busy = false;
          message = '单批最多 52 MiB，请减少勾选后重试';
        });
      }
    } on FormatException {
      if (valid()) {
        setState(() {
          busy = false;
          message = '请核对每组实况，一张照片和一段视频须一起选中';
        });
      }
    } catch (_) {
      if (valid()) reset();
    }
  }

  Widget field(
    String label,
    void Function(String) change, {
    String value = '',
    String id = '',
  }) => TextFormField(
    key: ValueKey((id, label)),
    initialValue: value,
    enabled: !busy,
    maxLength: 120,
    decoration: InputDecoration(labelText: label, counterText: ''),
    onChanged: (v) => setState(() {
      change(v.trim());
      selected.clear();
    }),
  );
  @override
  Widget build(BuildContext context) {
    final visible =
        rows.where((e) => notes[e.id]!.matches(month, who, theme)).toList()
          ..sort((a, b) => notes[a.id]!.time.compareTo(notes[b.id]!.time));
    return Scaffold(
      appBar: AppBar(
        title: const Text('原图整理与批量带走'),
        actions: [
          if (busy) TextButton(onPressed: reset, child: const Text('取消整理')),
        ],
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          key: ValueKey(rows),
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(message),
              if (!busy && rows.isEmpty)
                TextButton(
                  onPressed: active ? () => run(false) : null,
                  child: const Text('重新核对本人原件'),
                ),
              if (rows.isNotEmpty) ...[
                const Text('本次整理标签仅留在本页。未填拍摄时间时按日记日期排列。编辑或筛选后需重新勾选。'),
                field('年月 YYYY-MM', (v) => month = v, value: month),
                field('筛选人物', (v) => who = v, value: who),
                field('筛选主题', (v) => theme = v, value: theme),
                Text('符合 ${visible.length} 件 · 已勾选 ${selected.length} 件'),
                const Text(
                  '原件可能含定位信息。ZIP 包含配文和日期，不含日记正文。确认后交给系统分享，已送出的副本无法撤回。',
                ),
                FilledButton(
                  onPressed: busy || selected.isEmpty ? null : () => run(true),
                  child: const Text('带走所选原件与清单'),
                ),
                for (final e in visible) item(e),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget item(ArchiveEntry e) {
    final id = e.id, n = notes[id]!;
    return Column(
      key: ValueKey(id),
      children: [
        if (candidates[id] case final hint?) Text(hint),
        if (!n.valid) const Text('请填写有效日期和时区，如 2024-02-29T10:30:00+08:00'),
        if (!e.missing && e.kind == ArchiveKind.video)
          TextButton(
            onPressed: busy ? null : () => run(false, video: id),
            child: const Text('播放核对视频'),
          ),
        CheckboxListTile(
          title: Text('${rows.indexOf(e) + 1} · ${e.label}'),
          subtitle: Text(e.missing ? '缺件，请补齐后重试' : '${n.source} · ${n.time}'),
          value: selected.contains(id),
          onChanged: busy || e.missing || !n.valid
              ? null
              : (v) => setState(() {
                  if (v == true) {
                    selected.add(id);
                  } else {
                    selected.remove(id);
                  }
                }),
        ),
        if (pictures[id] case final bytes?)
          Image.memory(bytes, height: 128, cacheWidth: 320),
        if (!e.missing)
          ExpansionTile(
            title: const Text('整理标签、实况与配文'),
            children: [
              field('人物', (v) => n.person = v, value: n.person, id: id),
              field('主题', (v) => n.topic = v, value: n.topic, id: id),
              field(
                '拍摄时间 ISO 8601',
                (v) => n.captured = v,
                value: n.captured,
                id: id,
              ),
              field('实况组名（静图与动态填同名）', (v) => n.pair = v, value: n.pair, id: id),
              field('随原件带走的配文', (v) => n.caption = v, value: n.caption, id: id),
            ],
          ),
      ],
    );
  }
}

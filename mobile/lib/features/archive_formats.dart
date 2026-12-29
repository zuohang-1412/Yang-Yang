import 'clip_viewer.dart';
import 'media_groups.dart' show MediaRef;
import 'original_batch.dart';
import 'reminders.dart' show vault;

import 'package:uuid/uuid.dart';
import 'package:path_provider/path_provider.dart';

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show listEquals, visibleForTesting;
import 'package:share_plus/share_plus.dart';

import 'archive_package.dart';

import 'package:material_ui/material_ui.dart';

import 'archive_marks.dart';
import 'diary_store.dart';
import 'identity/data/identity_repository.dart';

part "original_picker.dart";

@visibleForTesting
Future<void> Function(File)? archiveDelivery;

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
  bool exporting = false;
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
      exporting = false;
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

  Future<List<ArchiveEntry>> scan(
    bool Function() valid, {
    Set<String>? selected,
    Map<String, Uint8List>? media,
  }) async {
    final owner = widget.owner, repo = widget.repo;
    setState(() {
      busy = true;
    });

    await archiveRecovery;
    if (!valid()) throw StateError("cancel");
    if (await repo.diaryOwner() != owner) throw StateError('session');
    final marks = ArchiveMarks(owner);
    await marks.load();
    await marks.sync(repo);
    if (!valid()) throw StateError('cancel');
    final local = await archiveSources(
      owner,
      marks,
      valid,
      selected: selected,
      media: media,
    );
    final board = await repo.authenticated((api, t) => api.archiveTexts(t));
    if (board.owner != owner || await repo.diaryOwner() != owner) {
      throw StateError('owner');
    }
    await marks.load();
    if (!valid()) throw StateError('cancel');
    return [
      for (final e in local)
        if (!marks.contains(e.id.split('/').first)) e,
      for (final gift in board.texts)
        (
          id: 'gift/${gift.copyId}',
          label: '${gift.title} · ${gift.byline}',
          kind: ArchiveKind.gift,
          missing: gift.missing || gift.body.trim().isEmpty,
          stamp: gift.copyId,
          author: gift.byline,
          date: '',
          accepted: gift.accepted,
          body: gift.body,
        ),
    ];
  }

  Future<void> export() async {
    final visit = ++generation;
    bool valid() => active && generation == visit;
    final chosen = items
        .where((e) => format.accepts(e.kind) && !excluded.contains(e.id))
        .toList();
    final ids = chosen.map((e) => e.id).toSet();
    final selectedCover = cover;
    final type = format.name;
    setState(() {
      busy = true;
      exporting = true;
      message = '正在核对来源与文件…';
    });
    try {
      Future<bool> matches([Map<String, Uint8List>? media]) async {
        final fresh = await scan(
          valid,
          selected: media == null ? null : ids,
          media: media,
        );
        return valid() &&
            listEquals(chosen, fresh.where((e) => ids.contains(e.id)).toList());
      }

      final media = <String, Uint8List>{};
      if (!await matches(media)) throw StateError('changed');
      final bytes = await packageBytes(type, chosen, media, selectedCover);
      if (!valid()) return;
      await publishPackage(bytes, () => matches(), (file) async {
        if (!valid()) throw StateError('cancel');
        if (archiveDelivery != null) return archiveDelivery!(file);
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
      }, sources: chosen);
      if (valid()) {
        setState(() {
          busy = false;
          exporting = false;
          message = '已试读核对，保存结果请在目标位置确认';
        });
      }
    } on RangeError {
      if (valid()) {
        clear();
        setState(() {
          message = '内容过大，请刷新后分批导出';
        });
      }
    } catch (_) {
      if (valid()) {
        clear();
        setState(() {
          message = '未导出，请联网刷新并重新选择';
        });
      }
    }
  }

  Future<void> refresh() async {
    if (!active || busy) return;
    final visit = ++generation;
    bool valid() => active && visit == generation;
    try {
      final fresh = await scan(valid);
      if (!valid()) return;
      setState(() {
        verified = true;
        items = fresh;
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
                    onSelected: busy
                        ? null
                        : (_) => setState(() {
                            format = f;
                            cover = null;
                          }),
                  ),
              ],
            ),
            if (format == ArchiveFormat.originals && verified)
              TextButton(
                onPressed: busy
                    ? null
                    : () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) =>
                              _OriginalPicker(widget.owner, widget.repo),
                        ),
                      ),
                child: const Text("原图整理与批量带走"),
              ),
            Text(message),
            if (busy) const LinearProgressIndicator(),
            if (exporting)
              TextButton(onPressed: clear, child: const Text('取消导出')),
            if (active && !busy && verified) ...[
              Text(
                '已选实有 $count 件 · 缺件 $missing 件',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              if (format == ArchiveFormat.pdf)
                Text(cover == null ? '纯文字封面' : '已选照片封面'),
              if (format == ArchiveFormat.data)
                const Text('JSON 记录与影像索引，按来源计件'),
              if (count > 0) const Text('试读通过后将打开系统分享。只有一个接收应用时，系统可能直接交给该应用。'),
              if (count > 0)
                FilledButton(onPressed: export, child: const Text('生成并试读导出包')),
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

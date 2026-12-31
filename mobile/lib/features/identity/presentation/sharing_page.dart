import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../../media_redaction.dart';
import '../../sharing.dart';
import '../../photo_copies.dart' show candidate;
import '../data/identity_repository.dart';

@visibleForTesting
VoidCallback? beforeSharingSave;

class SharingPage extends StatefulWidget {
  const SharingPage(this.owner, this.repo, {super.key});
  final String owner;
  final IdentityRepository repo;
  @override
  State<SharingPage> createState() => _SharingPageState();
}

class _SharingPageState extends State<SharingPage> with WidgetsBindingObserver {
  final session = IdentityRepository.sessionRevision.value;
  final editor = TextEditingController();
  String message = '', saved = '[]';
  bool busy = true, loaded = false;
  int generation = 0;
  List<RecordStamp> sources = [];
  bool get active =>
      mounted && session == IdentityRepository.sessionRevision.value;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(clear);
    storage();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(clear);
    editor.dispose();
    super.dispose();
  }

  void clear() {
    generation++;
    if (mounted) {
      setState(() {
        sources = [];
        busy = false;
        loaded = false;
        editor.clear();
        saved = '[]';
        message = '请重新读取';
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) clear();
  }

  Future<void> storage([String? next]) async {
    final ticket = ++generation;
    setState(() {
      busy = true;
      sources = [];
      message = '';
    });
    try {
      if (next != null) beforeSharingSave?.call();
      final result = await widget.repo.reviewData(
        widget.owner,
        session,
        () => active && generation == ticket,
        draft: true,
        sharing: true,
        expected: saved,
        next: next,
      );
      if (!active || ticket != generation) return;
      if (result != '[]' && !validNote(result)) throw const FormatException();
      setState(() {
        saved = result;
        editor.text = result == '[]' ? '' : result;
        busy = false;
        loaded = true;
      });
    } catch (_) {
      if (active && ticket == generation) {
        setState(() {
          message = '保存状态未确认，请重新读取';
          busy = false;
          loaded = false;
        });
      }
    }
  }

  Future<void> pick([RecordStamp? source]) async {
    final ticket = ++generation;
    setState(() {
      busy = true;
      message = '';
    });
    try {
      if (source == null) {
        final index = await widget.repo.authenticatedOwner(
          widget.owner,
          (a, t) => a.privateRecordIndex(t),
        );
        if (!active || ticket != generation) return;
        sources = index.items
            .where((r) => r.kind == 'diary' && !r.deleted)
            .toList();
        if (sources.isEmpty) message = '暂无已同步日记';
      } else {
        final record = await widget.repo.authenticatedOwner(
          widget.owner,
          (a, t) => a.readPrivateRecord(
            RecordKey(kind: 'diary', record: source.record),
            t,
          ),
        );
        if (!active || ticket != generation) return;
        final row = <String, dynamic>{
          ...jsonDecode(record.payload) as Map<String, dynamic>,
          'id': source.record,
        };
        if (!shareable(row, record.version, source.version)) {
          throw const FormatException();
        }
        final homes = await widget.repo.authenticatedOwner(
          widget.owner,
          (a, t) => a.localFamilies(t),
        );
        if (!active || ticket != generation) return;
        final home = homes.items
            .where(
              (h) => candidate(
                row,
                widget.owner,
                h.familyId,
                video: row['video'] != null,
              ),
            )
            .single;
        final media = <String, dynamic>{
          for (final k in [
            'id',
            'author',
            'photo',
            'video',
            'journalFamily',
            'photoHash',
          ])
            if (row.containsKey(k)) k: row[k],
        };
        if (!mounted) return;
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => MediaRedaction(
              owner: widget.owner,
              home: home,
              repo: widget.repo,
              rows: [media],
              sharingNote: saved,
              sourceVersion: source.version,
            ),
          ),
        );
      }
    } catch (_) {
      if (active && ticket == generation) {
        message = '仅限本人单一小家的无人物原片。多人授权不全、儿童资料、敏感附件或版本变化均不可用，请重新选择。';
      }
    } finally {
      if (active && ticket == generation) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('分享前检查')),
    body: !active
        ? const SizedBox.shrink()
        : SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '仅本人本机。请另写经验，不填姓名、儿童线索、地址或附件。不调用模型。审核值守、举报与申诉未就绪，不送审、不公开。',
                ),
                if (message.isNotEmpty) Text(message),
                if (busy)
                  const LinearProgressIndicator()
                else if (!loaded)
                  OutlinedButton(onPressed: storage, child: const Text('重试读取'))
                else ...[
                  TextField(
                    controller: editor,
                    maxLength: 300,
                    maxLines: 3,
                    decoration: const InputDecoration(labelText: '独立文字稿'),
                    onChanged: (_) => setState(() {
                      sources = [];
                      message = '';
                    }),
                  ),
                  if (editor.text != saved)
                    FilledButton(
                      onPressed: () {
                        if (!validNote(editor.text)) {
                          setState(() => message = '仅用中文和中文标点，去掉敏感线索后再保存');
                          return;
                        }
                        storage(editor.text);
                      },
                      child: const Text('保存受限文字稿'),
                    ),
                  if (saved != '[]')
                    TextButton(
                      onPressed: () => storage('[]'),
                      child: const Text('清空本机稿'),
                    ),
                  if (saved != '[]' && saved == editor.text) ...[
                    const Text('仅选本人已同步日记。按索引顺序逐条打开，原文与附件不进入稿件。离开预览后重新选择。'),
                    OutlinedButton(
                      onPressed: () => pick(),
                      child: const Text('手选已同步素材'),
                    ),
                    for (final (i, r) in sources.indexed)
                      TextButton(
                        onPressed: () => pick(r),
                        child: Text('日记 ${i + 1} · 第 ${r.version} 版'),
                      ),
                  ],
                ],
              ],
            ),
          ),
  );
}

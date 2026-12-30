import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import 'diary_store.dart';
import 'identity/data/identity_repository.dart';
import 'offline_record.dart';

typedef _Source = ({String item, String? batch, String label});

class DiaperCare extends StatefulWidget {
  const DiaperCare(this.repo, this.owner, this.child, {super.key});
  final IdentityRepository repo;
  final String owner;
  final LetterChild child;
  @override
  State<DiaperCare> createState() => _CareState();
}

class _CareState extends State<DiaperCare> with WidgetsBindingObserver {
  final revision = IdentityRepository.sessionRevision.value;
  final scope = IdentityRepository.receiptScope.value;
  final name = TextEditingController();
  final sources = <_Source>[];
  List<Map<String, dynamic>>? rows;
  String kind = '湿', message = '';
  _Source? source;
  Uint8List? photo, preview;
  String? viewing;
  bool busy = false, foreground = true, picking = false;
  int epoch = 0;
  Timer? timer;
  bool get live =>
      mounted &&
      foreground &&
      revision == IdentityRepository.sessionRevision.value &&
      scope == IdentityRepository.receiptScope.value;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(clear);
    IdentityRepository.receiptScope.addListener(clear);
    timer = Timer.periodic(const Duration(seconds: 8), (_) {
      if (live && !busy && !picking && rows != null) refresh();
    });
    refresh();
  }

  @override
  void dispose() {
    timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(clear);
    IdentityRepository.receiptScope.removeListener(clear);
    name.dispose();
    super.dispose();
  }

  void clear() {
    epoch++;
    setState(() {
      preview = null;
      viewing = null;
      rows = null;
      busy = false;
      sources.clear();
      source = null;
      message = '';
      photo = null;
      name.clear();
      kind = '湿';
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    if (!foreground) {
      if (picking) {
        epoch++;
        setState(() {
          preview = null;
          viewing = null;
          rows = null;
          sources.clear();
          busy = false;
        });
      } else {
        clear();
      }
    } else if (!picking) {
      refresh();
    }
  }

  Future<void> pick() async {
    setState(() => picking = true);
    try {
      final bytes = await const MethodChannel('yangyang/reminders')
          .invokeMethod<Uint8List>('journalPhoto');
      if (bytes != null) {
        final image = await decodePhoto(bytes, preview: true);
        try {
          final png = await image.toByteData(format: ui.ImageByteFormat.png);
          if (mounted) photo = png?.buffer.asUint8List();
        } finally {
          image.dispose();
        }
      }
    } catch (_) {
      message = '请选择不超过 4 MB 的有效照片';
    } finally {
      if (mounted) {
        setState(() => picking = false);
        if (live) await refresh();
      }
    }
  }

  Future<void> refresh({CareEntry? entry, String? show}) async {
    if (!live || busy) return;
    final ticket = ++epoch;
    bool active() => live && ticket == epoch;
    Future<bool> verify() async =>
        active() &&
        (await widget.repo.letterChildren(widget.owner, revision)).any(
          (c) =>
              c.target == widget.child.target &&
              c.storyRef == widget.child.storyRef,
        ) &&
        active();
    setState(() => busy = true);
    try {
      if (show != null) {
        final bytes = await carePhoto(
          widget.owner,
          widget.child.target,
          show,
          verify,
        );
        if (active()) {
          setState(() {
            preview = bytes;
            viewing = show;
          });
        }
        return;
      }
      final history = await localCare(
        widget.owner,
        widget.child.target,
        verify,
        entry: entry,
      );
      if (!active()) return;
      final data = await localInventory(
        widget.owner,
        () async => active(),
        omitPhotos: true,
      );
      if (!active()) return;
      sources.clear();
      for (final row in data.items) {
        if (row['unit'] != '片') continue;
        var loose = row['quantity'] as int;
        void add(String? batch, String label, int n) {
          if (n > 0) {
            sources.add((
              item: row['id'],
              batch: batch,
              label: "${row['name']} · ${row['location']} · $label · 剩 $n 片",
            ));
          }
        }

        for (final (i, b) in (row['batches'] as List).indexed) {
          final n = b['remaining'] as int;
          loose -= n;
          add(b['id'], '第${i + 1}批', n - (b['reserved'] as int));
        }
        add(null, '未分批', loose);
      }
      setState(() {
        rows = history;
        if (entry != null) {
          photo = null;
          source = null;
          name.clear();
          message = entry.item == null ? '已保存 · 未扣库存' : '已保存 · 已扣 1 片';
        } else if (source != null && !sources.contains(source)) {
          message = '库存已变化，请重新选择或取消关联';
        }
      });
    } catch (e) {
      if (active()) {
        if (e is StateError && e.message == 'stock') {
          setState(() {
            message = '库存不足，未保存。请取消关联或重新选择';
          });
        } else {
          clear();
        }
      }
    } finally {
      if (active()) setState(() => busy = false);
    }
  }

  void save() {
    final custom = kind == '自定义' ? name.text.trim() : '';
    if (kind == '自定义' && (custom.isEmpty || custom.runes.length > 32)) {
      setState(() => message = '请填写 1 至 32 字的护理项目');
      return;
    }
    refresh(
      entry: (
        id: const Uuid().v4(),
        kind: kind,
        name: custom,
        time: DateTime.now().millisecondsSinceEpoch,
        item: source?.item,
        batch: source?.batch,
        photo: photo,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final history = rows;
    final enabled = !busy && !picking;
    final diaper = diaperKinds.contains(kind);
    return Scaffold(
      appBar: AppBar(title: const Text('换尿布与护理')),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (history == null || !live) ...[
                if (busy || picking)
                  const LinearProgressIndicator()
                else
                  TextButton(
                    onPressed: live ? () => refresh() : null,
                    child: const Text('未能核验代管权限，点此重试'),
                  ),
              ] else ...[
                Text(widget.child.label),
                const Text('仅本人本机可见 · 湿表示排尿，混合表示尿和便便，只算一次更换'),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final k in [...diaperKinds, '洗澡', '抚触', '自定义'])
                      ChoiceChip(
                        label: Text(k),
                        selected: kind == k,
                        onSelected: enabled
                            ? (_) => setState(() {
                                kind = k;
                                source = null;
                                message = '';
                              })
                            : null,
                      ),
                  ],
                ),
                if (kind == '自定义')
                  TextField(
                    controller: name,
                    enabled: enabled,
                    maxLength: 32,
                    decoration: const InputDecoration(labelText: '护理项目'),
                  ),
                if (diaper) ...[
                  const Text('关联耗材（可选） · 仅列本人有余量的片装库存'),
                  Wrap(
                    spacing: 8,
                    children: [
                      ChoiceChip(
                        label: const Text('不关联'),
                        selected: source == null,
                        onSelected: enabled
                            ? (_) => setState(() => source = null)
                            : null,
                      ),
                      for (final s in sources)
                        ChoiceChip(
                          label: Text(s.label),
                          selected: source == s,
                          onSelected: enabled
                              ? (_) => setState(() => source = s)
                              : null,
                        ),
                    ],
                  ),
                ],
                if (photo != null) Image.memory(photo!, height: 100),
                TextButton(
                  onPressed: !enabled
                      ? null
                      : photo == null
                      ? pick
                      : () => setState(() => photo = null),
                  child: Text(photo == null ? '添加照片（可选，仅存本机缩略图）' : '移除照片'),
                ),
                FilledButton(
                  onPressed:
                      enabled && (source == null || sources.contains(source))
                      ? save
                      : null,
                  child: Text(
                    source != null
                        ? '确认更换并扣 1 片'
                        : diaper
                        ? '确认更换，不扣库存'
                        : '保存护理',
                  ),
                ),
                Text(message),
                const Divider(),
                Text(
                  '更换 ${history.where((r) => diaperKinds.contains(r["kind"])).length} 次 · 共 ${history.length} 条记录',
                ),
                for (final r in history) ...[
                  ListTile(
                    title: Text(r['kind'] == '自定义' ? r['name'] : r['kind']),
                    subtitle: Text(
                      "${DateTime.fromMillisecondsSinceEpoch(r['time']).toString().substring(0, 16)}${r['item'] == null ? '' : ' · 已扣 1 片'}",
                    ),
                    trailing: r['attached'] == 0
                        ? null
                        : TextButton(
                            onPressed: !enabled
                                ? null
                                : () => viewing == r['id']
                                      ? setState(() {
                                          preview = null;
                                          viewing = null;
                                        })
                                      : refresh(show: r['id']),
                            child: Text(viewing == r['id'] ? '收起' : '查看照片'),
                          ),
                  ),
                  if (viewing == r['id'] && preview != null)
                    Image.memory(preview!, height: 180),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }
}

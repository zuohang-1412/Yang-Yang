import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'diary_store.dart';
import 'identity/data/identity_repository.dart';
import 'offline_record.dart';

String _stamp(DateTime d) => d.toLocal().toString().substring(0, 16);

class VisitTimeline extends StatefulWidget {
  const VisitTimeline(this.repo, this.owner, this.child, {super.key});
  final IdentityRepository repo;
  final String owner;
  final LetterChild? child;
  @override
  State<VisitTimeline> createState() => _VisitState();
}

class _VisitState extends State<VisitTimeline> with WidgetsBindingObserver {
  final scroll = ScrollController();
  final revision = IdentityRepository.sessionRevision.value;
  final scope = IdentityRepository.receiptScope.value;
  final at = TextEditingController(text: _stamp(DateTime.now()));
  final value = TextEditingController(),
      source = TextEditingController(),
      doctor = TextEditingController(),
      clinic = TextEditingController();
  String get target => widget.child?.target ?? 'self';
  String kind = '症状', unit = '', message = '';
  List<Visit>? rows;
  Visit? editing, opening;
  VisitConflict? conflict;
  Uint8List? file;
  bool text = false, busy = false, foreground = true, picking = false;
  ui.Image? image;
  String? document;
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
    IdentityRepository.sessionRevision.addListener(lock);
    IdentityRepository.receiptScope.addListener(lock);
    timer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (live && !busy && !picking && rows != null) refresh();
    });
    refresh();
  }

  @override
  void didUpdateWidget(VisitTimeline old) {
    super.didUpdateWidget(old);
    if (old.owner != widget.owner ||
        old.child != widget.child ||
        old.repo != widget.repo) {
      lock();
      refresh();
    }
  }

  @override
  void dispose() {
    scroll.dispose();
    timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(lock);
    IdentityRepository.receiptScope.removeListener(lock);
    for (final c in [at, value, source, doctor, clinic]) {
      c.dispose();
    }
    closeFile();
    super.dispose();
  }

  void closeFile() {
    image?.dispose();
    image = null;
    document = null;
    opening = null;
  }

  void reset([Visit? e]) {
    editing = e;
    conflict = null;
    file = null;
    text = false;
    message = '';
    kind = e?.kind ?? '症状';
    unit = e?.unit ?? '';
    at.text = _stamp(e?.at ?? DateTime.now());
    value.text = e?.value ?? '';
    source.text = e?.source ?? '';
    clinic.text = e?.clinic ?? '';
    doctor.text = e?.doctor ?? '';
  }

  static const unavailable = '未能核验权限，请返回后重试';

  void lock() {
    epoch++;
    setState(() {
      rows = null;
      busy = false;
      picking = false;
      closeFile();
      reset();
      message = unavailable;
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    if (!foreground) {
      // System pickers obscure the form. Keep only its draft until revalidation.
      if (picking) {
        setState(() {
          rows = null;
          closeFile();
          conflict = null;
        });
      } else {
        lock();
      }
    } else if (!picking) {
      refresh();
    }
  }

  Future<bool> authorized() async {
    final child = widget.child;
    if (child == null) {
      return await widget.repo.authenticatedOwner(
        widget.owner,
        (api, t) async => (await api.myProfile(t)).yangyangId == widget.owner,
      );
    }
    return (await widget.repo.letterChildren(
      widget.owner,
      revision,
    )).contains(child);
  }

  Future<void> pick(bool txt) async {
    final ticket = ++epoch;
    setState(() {
      picking = true;
      rows = null;
      closeFile();
      message = '';
    });
    try {
      final bytes = await const MethodChannel('yangyang/reminders')
          .invokeMethod<Uint8List>(txt ? 'visitText' : 'journalPhoto');
      if (bytes != null) {
        if (txt) {
          if (bytes.length > 65536 ||
              utf8.decode(bytes).trim().isEmpty ||
              bytes.contains(0)) {
            throw const FormatException();
          }
        } else {
          (await decodePhoto(bytes, preview: false)).dispose();
        }
        if (mounted && ticket == epoch) {
          file = bytes;
          text = txt;
        }
      }
    } catch (_) {
      if (ticket == epoch) message = '无法读取，请选 4 MB 内图片或 64 KB 内 UTF-8 文本';
    } finally {
      if (mounted && ticket == epoch) {
        picking = false;
        if (live) await refresh();
      }
    }
  }

  Future<void> refresh({
    Visit? entry,
    Visit? show,
    VisitConflict? approval,
  }) async {
    if (!live || busy || picking) return;
    final ticket = ++epoch;
    bool valid() => live && ticket == epoch;
    Future<bool> verify() async =>
        valid() &&
        await authorized().timeout(const Duration(seconds: 5)) &&
        valid();
    setState(() => busy = true);
    try {
      if (show != null) {
        final bytes = await visitFile(widget.owner, target, show.id, verify);
        if (!valid()) return;
        final decoded = show.text
            ? null
            : await decodePhoto(bytes, preview: false);
        if (!valid()) {
          decoded?.dispose();
          return;
        }
        setState(() {
          closeFile();
          opening = show;
          image = decoded;
          if (show.text) document = utf8.decode(bytes);
        });
      } else {
        final result = await localVisits(
          widget.owner,
          target,
          verify,
          entry: entry,
          approval: approval,
        );
        if (!valid()) return;
        setState(() {
          rows = result;
          if (message == unavailable) message = '';
          if (entry != null) {
            reset();
            message = '已保存到本机';
          }
        });
      }
    } on VisitConflict catch (c) {
      if (valid()) setState(() => conflict = c);
    } catch (_) {
      if (valid()) lock();
    } finally {
      if (valid()) setState(() => busy = false);
    }
  }

  void save() {
    final time = DateTime.tryParse(at.text);
    if (time == null || _stamp(time) != at.text) {
      setState(() => message = '请输入有效时间 YYYY-MM-DD HH:mm');
      return;
    }
    final e = Visit(
      kind,
      time,
      value.text.trim(),
      unit,
      source.text.trim(),
      clinic: clinic.text.trim(),
      doctor: doctor.text.trim(),
      previous: editing?.id,
      file: file,
      text: text,
    );
    try {
      e.validate();
    } on FormatException catch (error) {
      setState(() => message = error.message);
      return;
    }
    refresh(entry: e);
  }

  Widget button(String label, VoidCallback action) =>
      OutlinedButton(onPressed: busy ? null : action, child: Text(label));
  Widget input(String label, TextEditingController c) => TextField(
    controller: c,
    decoration: InputDecoration(labelText: label),
    enableSuggestions: false,
    autocorrect: false,
    maxLines: null,
  );
  String summary(Visit v) =>
      '${_stamp(v.at)} · ${v.kind} · ${v.value} ${v.unit}\n来源 · ${v.source}'
      '${v.clinic.isEmpty ? '' : '\n机构 · ${v.clinic}'}'
      '${v.doctor.isEmpty ? '' : ' · 医生 ${v.doctor}'}';
  Widget form() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (editing != null) ...[
        const Text('更正后保留原记录，原附件仅在旧版查看。需要时请重新添加。'),
        button('取消更正', () => setState(() => reset())),
      ],
      Wrap(
        spacing: 6,
        children: [
          for (final k in visitKinds)
            ChoiceChip(
              label: Text(k),
              selected: kind == k,
              onSelected: (_) => setState(() {
                if (kind != k) {
                  kind = k;
                  unit = visitUnits[k]?.first ?? '';
                  value.clear();
                }
              }),
            ),
        ],
      ),
      input(
        kind == '复诊安排' ? '计划时间 YYYY-MM-DD HH:mm' : '发生时间 YYYY-MM-DD HH:mm',
        at,
      ),
      input(unit.isEmpty ? '记录内容' : '测量原值', value),
      if (unit.isNotEmpty)
        Wrap(
          children: [
            for (final u in visitUnits[kind]!)
              ChoiceChip(
                label: Text(u),
                selected: u == unit,
                onSelected: (_) => setState(() => unit = u),
              ),
          ],
        ),
      input('来源（必填）', source),
      input('机构（选填）', clinic),
      input('医生（选填）', doctor),
      Wrap(
        spacing: 8,
        children: [
          button('报告图片', () => pick(false)),
          button('文档 TXT', () => pick(true)),
          if (file != null)
            button(text ? '移除文档' : '移除图片', () => setState(() => file = null)),
        ],
      ),
      if (message.isNotEmpty) Text(message),
      FilledButton(
        onPressed: busy ? null : save,
        child: Text(editing == null ? '保存记录' : '保存更正'),
      ),
    ],
  );
  @override
  Widget build(BuildContext context) {
    final data = rows;
    final c = conflict;
    final byId = {for (final v in data ?? const <Visit>[]) v.id: v};
    final replaced = data?.map((v) => v.previous).toSet() ?? {};
    return Scaffold(
      appBar: AppBar(title: const Text('症状与就诊')),
      body: SafeArea(
        child: data == null || !live
            ? Center(
                child: Text(
                  picking
                      ? '正在选择附件'
                      : message.isEmpty
                      ? '核验中'
                      : message,
                ),
              )
            : SingleChildScrollView(
                controller: scroll,
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      widget.child?.label ?? '本人 · ${widget.owner}',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const Text('仅当前账号本机保存。复诊安排不代表已经就诊。'),
                    if (opening != null) ...[
                      button('关闭附件', () => setState(closeFile)),
                      Text(summary(opening!)),
                      if (image != null)
                        InteractiveViewer(
                          maxScale: 8,
                          child: RawImage(image: image, fit: BoxFit.contain),
                        ),
                      if (document != null) Text(document!),
                    ] else if (c != null) ...[
                      const Text('同类记录相距不超过 30 分钟，请核对'),
                      for (final candidate in c.near)
                        Text(
                          '已有 · ${summary(candidate)}\n记录人 ${candidate.author}',
                        ),
                      Text('本次 · ${summary(c.draft)}'),
                      button('返回修改', () => setState(() => conflict = null)),
                      button(
                        '已核对，分别保留',
                        () => refresh(entry: c.draft, approval: c),
                      ),
                    ] else ...[
                      form(),
                      const Divider(height: 32),
                      Text(
                        '时间线 · ${data.length} 条（含更正历史）',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      for (final v in data)
                        Card(
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (replaced.contains(v.id))
                                  const Text('旧版 · 已更正'),
                                if (v.previous != null)
                                  Text(
                                    '更正自 #${v.previous!.substring(0, 8)} · ${_stamp(byId[v.previous]!.saved)} 录入',
                                  ),
                                Text(summary(v)),
                                Text(
                                  '记录人 ${v.author} · 录入 ${_stamp(v.saved)} · #${v.id.substring(0, 8)}',
                                ),
                                Wrap(
                                  children: [
                                    if (v.attached)
                                      button(
                                        v.text ? '查看文档' : '查看图片',
                                        () => refresh(show: v),
                                      ),
                                    if (!replaced.contains(v.id))
                                      button('更正', () {
                                        setState(() => reset(v));
                                        scroll.jumpTo(0);
                                      }),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ],
                ),
              ),
      ),
    );
  }
}

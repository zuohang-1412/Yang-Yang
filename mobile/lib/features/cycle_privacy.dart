import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';
import 'package:share_plus/share_plus.dart';

import 'identity/data/identity_repository.dart';

const _fields = ['流量', '疼痛', '体温（℃）', '分泌物', '情绪', '试纸', '漏记', '来源'];

String cycleFile(
  List<PeriodDates> rows,
  Map<String, List<String>> days,
  Set<String> dates,
  Set<String> fields,
) {
  final output = <String, Map<String, String>>{};
  void add(String date, String field, String value) {
    if (value.isNotEmpty && dates.contains(date) && fields.contains(field)) {
      (output[date] ??= {})[field] = value;
    }
  }

  for (final (start, end) in rows) {
    add(start, '开始日', start);
    add(end, '结束日', end);
  }
  for (final date in dates.toList()..sort()) {
    final values = days[date];
    if (values != null) {
      for (var i = 0; i < _fields.length; i++) {
        add(date, _fields[i], values[i]);
      }
    }
  }
  return const JsonEncoder.withIndent('  ').convert(output);
}

// Only files with our exact UUID namespace are eligible. A complete copy
// may already be in use even if the app died before the chooser returned.
final _ownName = RegExp(
  r'^item-[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\.json$',
);
final cycleRecovery = getTemporaryDirectory()
    .then(recoverCycleFiles)
    .then((_) => true, onError: (Object _) => false);
Future<void> recoverCycleFiles(Directory root) async {
  final cache = Directory('${root.path}/share_plus');
  await for (final dir in root.list(followLinks: false)) {
    if (dir is! Directory ||
        !RegExp(r'^yy-local-json-[a-zA-Z0-9_-]+$')
            .hasMatch(dir.path.split('/').last)) {
      continue;
    }
    await for (final source in dir.list(followLinks: false)) {
      if (source is! File) continue;
      final name = source.uri.pathSegments.last;
      if (!_ownName.hasMatch(name)) continue;
      final copy = File('${cache.path}/$name');
      if (await copy.exists() && await source.length() != await copy.length()) {
        await copy.delete();
      }
    }
    await dir.delete(recursive: true);
  }
  if (!await cache.exists()) return;
  final cutoff = DateTime.now().subtract(const Duration(days: 1));
  await for (final file in cache.list(followLinks: false)) {
    if (file is File &&
        _ownName.hasMatch(file.uri.pathSegments.last) &&
        (await file.lastModified()).isBefore(cutoff)) {
      await file.delete();
    }
  }
}

// Integration tests replace only the OS handoff.
Future<ShareResult> Function(File)? cycleDelivery;
Future<ShareResultStatus> deliverCycle(
  Directory parent,
  String body,
  Future<bool> Function() valid,
  Future<ShareResult> Function(File) send,
) async {
  if (body == '{}' || !await valid()) throw StateError('请重新核对');
  final dir = await parent.createTemp('yy-local-json-');
  final name = 'item-${const Uuid().v4()}.json';
  try {
    final file = await File('${dir.path}/$name')
        .writeAsString(body, flush: true);
    if (await file.readAsString() != body || !await valid()) {
      throw StateError('请重新核对');
    }
    var remove = true;
    try {
      final status = (await send(file)).status;
      remove = status == ShareResultStatus.dismissed;
      return status;
    } finally {
      if (remove) {
        final copy = File('${parent.path}/share_plus/$name');
        if (await copy.exists()) await copy.delete();
      }
    }
  } finally {
    await dir.delete(recursive: true);
  }
}

class CyclePrivacy extends StatefulWidget {
  const CyclePrivacy(
    this.repo,
    this.owner,
    this.revision,
    this.rows,
    this.log,
    this.enabled, {
    super.key,
  });
  final IdentityRepository repo;
  final String owner;
  final int revision;
  final List<PeriodDates> rows;
  final CycleLog log;
  final bool enabled;
  @override
  State<CyclePrivacy> createState() => _Privacy();
}

class _Privacy extends State<CyclePrivacy> {
  final name = TextEditingController(), time = TextEditingController();
  final dates = <String>{}, fields = <String>{};
  final scope = IdentityRepository.receiptScope.value;
  String? prompt, preview, message;
  bool busy = false, open = false;
  Timer? timer;
  bool get active =>
      mounted &&
      IdentityRepository.receiptScope.value == scope &&
      IdentityRepository.sessionRevision.value == widget.revision;
  @override
  void initState() {
    super.initState();
    configure();
    timer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (active && prompt != null && !busy) configure();
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    name.dispose();
    time.dispose();
    super.dispose();
  }

  Future<void> configure([String? value]) async {
    final initial = timer == null;
    if (value != null) setState(() => busy = true);
    try {
      final saved = await widget.repo.cyclePrompt(
        widget.owner,
        widget.revision,
        active: () => active,
        set: value,
      );
      if (!active) return;
      setState(() {
        prompt = saved;
        if (initial || value != null) {
          name.text = saved?.substring(6) ?? '';
          time.text = saved?.substring(0, 5) ?? '';
          message = null;
        }
      });
    } catch (_) {
      if (active) {
        setState(() {
          prompt = null;
          message = '请核对权限、名称（1 至 40 字）和时间（HH:mm），设置未确认';
        });
      }
    } finally {
      if (active && value != null) setState(() => busy = false);
    }
  }

  String get body => cycleFile(widget.rows, widget.log.days, dates, fields);
  Future<void> export() async {
    final text = preview!;
    setState(() => busy = true);
    bool current() =>
        active && widget.enabled && preview == text && body == text;
    Future<bool> valid() async {
      if (!current()) return false;
      await widget.repo.cyclePrompt(
        widget.owner,
        widget.revision,
        active: current,
        snapshot: (rows: widget.rows, days: widget.log.raw),
      );
      return current();
    }

    try {
      if (!await cycleRecovery) throw StateError('缓存未核对');
      final status = await deliverCycle(
        await getTemporaryDirectory(),
        text,
        valid,
        (file) async {
          if (!current()) throw StateError('失效');
          if (cycleDelivery != null) return cycleDelivery!(file);
          final box = context.findRenderObject() as RenderBox;
          return SharePlus.instance.share(
            ShareParams(
              files: [XFile(file.path)],
              sharePositionOrigin: box.localToGlobal(Offset.zero) & box.size,
            ),
          );
        },
      );
      message = status == ShareResultStatus.dismissed
          ? '已取消导出'
          : '请在所选位置确认是否保存';
    } catch (_) {
      message = '导出未确认，请重新核对';
    }
    if (active) {
      setState(() {
        busy = false;
        reset();
      });
    }
  }

  void reset() {
    preview = null;
    dates.clear();
    fields.clear();
    open = false;
  }

  @override
  Widget build(BuildContext context) {
    final ready = widget.enabled && !busy;
    final now = DateTime.now().toIso8601String().substring(11, 16);
    final all = {
      ...widget.log.days.keys,
      for (final row in widget.rows) ...[row.$1, row.$2],
    }..remove('');
    Widget button(String label, VoidCallback callback) =>
        OutlinedButton(onPressed: ready ? callback : null, child: Text(label));
    Widget choices(Iterable<String> options, Set<String> selected) => Wrap(
      spacing: 8,
      children: [
        for (final option in options)
          FilterChip(
            label: Text(option),
            selected: selected.contains(option),
            onSelected: ready
                ? (yes) => setState(() {
                    if (yes) {
                      selected.add(option);
                    } else {
                      selected.remove(option);
                    }
                  })
                : null,
          ),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Divider(),
        const Text('每日提醒 · 到点后仅在本页显示，当天再打开仍可见。后台和锁屏不通知'),
        if (prompt != null)
          Text(
            '${now.compareTo(prompt!.substring(0, 5)) >= 0 ? "今日提醒" : "已设置"} · $prompt',
          ),
        for (final (controller, label) in [
          (name, '提醒名称'),
          (time, '每天时间 HH:mm'),
        ])
          TextField(
            key: ValueKey(label),
            controller: controller,
            enabled: ready,
            enableSuggestions: false,
            autocorrect: false,
            decoration: InputDecoration(labelText: label),
          ),
        button(
          '保存每日提醒',
          () => configure('${time.text.trim()} ${name.text.trim()}'),
        ),
        if (prompt != null) button('关闭每日提醒', () => configure('')),
        if (message != null) Text(message!),
        if (!open)
          button(
            '私密导出',
            () => setState(() {
              open = true;
              message = null;
            }),
          )
        else ...[
          if (preview == null) ...[
            const Text('选择实记日期（可多选）'),
            choices(all.toList()..sort(), dates),
            const Text('选择资料 · 起止日分别选择'),
            choices(['开始日', '结束日', ..._fields], fields),
            button(
              '预览所选实记',
              () => setState(() {
                final text = body;
                if (text == '{}') {
                  message = '所选日期和资料没有实记';
                } else {
                  message = null;
                  preview = text;
                }
              }),
            ),
          ] else ...[
            const Text('核对 JSON 文件 · 明文文件，保存后由你保管，暂停无法收回副本'),
            Text(preview!),
            button('返回修改选择', () => setState(() => preview = null)),
            button('确认导出', export),
          ],
          button(
            '取消导出',
            () => setState(() {
              reset();
              message = null;
            }),
          ),
        ],
      ],
    );
  }
}

import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:material_ui/material_ui.dart';

import 'identity/data/identity_repository.dart';
import 'offline_record.dart';
import 'preparation_record.dart';

class PreparationPanel extends StatefulWidget {
  const PreparationPanel(
    this.repository,
    this.owner,
    this.revision,
    this.active,
    this.picking, {
    super.key,
    this.report = false,
  });
  final bool report;
  final IdentityRepository repository;
  final String owner;
  final int revision;
  final bool Function() active;
  final Future<void> Function(Future<void> Function(), Future<bool> Function())
  picking;
  @override
  State<PreparationPanel> createState() => _Panel();
}

class _Panel extends State<PreparationPanel> {
  final rows = <_Row>[];
  bool get report => widget.report;
  final input = [
    for (final _ in PreparationRecord.labels) TextEditingController(),
  ];
  PreparationFolder? folder;
  String? message;
  String image = '';
  bool busy = false, editing = false, covered = false;
  int? index, removing, viewing;
  final form = GlobalKey();
  bool active() => mounted && widget.active();
  @override
  void dispose() {
    for (final c in input) {
      c.dispose();
    }
    super.dispose();
  }

  void reset() {
    rows.clear();
    for (final c in input) {
      c.clear();
    }
    message = index = removing = viewing = null;
    editing = false;
    image = '';
  }

  Future<void> load({
    bool save = false,
    bool delete = false,
    bool resume = false,
  }) async {
    if (busy || !active()) return;
    setState(() {
      busy = true;
      if (!resume) message = null;
    });
    try {
      if (save && rows.any((r) => r.saved && !r.checked)) {
        setState(() => message = '请重新核对已有项目，或明确移除该项');
        return;
      }
      final entry = save
          ? PreparationRecord(
              input.map((e) => e.text.trim()).toList(),
              image,
              rows: report
                  ? [
                      for (final r in rows)
                        if (r.checked) r.values,
                    ]
                  : null,
            )
          : null;
      if (entry != null) {
        try {
          await entry.validate();
        } on FormatException catch (e) {
          if (active()) setState(() => message = e.message);
          return;
        }
      }
      if (!active()) return;
      final data = await widget.repository.preparation(
        widget.owner,
        widget.revision,
        active: active,
        report: report,
        expected: save || delete ? folder!.version : null,
        index: delete
            ? removing
            : save
            ? index
            : null,
        record: entry,
      );
      if (!active()) return;
      if (resume && data.version != folder!.version) throw StateError('已变更');
      setState(() {
        if (!resume) reset();
        folder = data;
        covered = false;
        if (save) message = '已保存到本机';
        if (delete) message = '已删除本机资料及所附原报告';
      });
    } catch (_) {
      if (active()) {
        setState(() {
          reset();
          covered = false;
          folder = null;
          message = '无法核对资料或保存状态，请重新读取。资料夹最多 100 条，图片合计约 8 MB。';
        });
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> pick() async {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      busy = true;
      covered = true;
      viewing = null;
      message = null;
    });
    await widget.picking(
      () async {
        try {
          await WidgetsBinding.instance.endOfFrame;
          if (!active()) return;
          final bytes = await const MethodChannel('yangyang/reminders')
              .invokeMethod<Uint8List>('journalPhoto');
          if (bytes == null || !active()) return;
          final encoded = await readPhoto(XFile.fromData(bytes));
          if (!active()) return;
          image = encoded;
          if (report) {
            rows.clear();
            try {
              final text = await const MethodChannel('yangyang/reminders')
                  .invokeMethod<String>('receiptOCR', bytes)
                  .timeout(const Duration(seconds: 20));
              if (!active()) return;
              for (final row in reportCandidates(text ?? '')) {
                rows.add(_Row(row));
              }
            } catch (_) {
              /* The original remains available for manual review. */
            }
            if (active() && rows.isEmpty) message = '未识别到完整项目，可手填或只保留原图';
          }
        } catch (_) {
          if (active()) message = '未更换报告，请选择有效的 PNG 或 JPEG 原图';
        } finally {
          if (mounted) {
            setState(() => busy = false);
          }
        }
      },
      () async {
        if (!active() || busy) return false;
        await load(resume: true);
        return active() && folder != null && !covered;
      },
    );
  }

  void edit([int? i]) {
    setState(() {
      reset();
      editing = true;
      index = i;
      if (i != null) {
        final entry = folder!.records[i];
        for (var n = 0; n < input.length; n++) {
          input[n].text = entry.fields[n];
        }
        image = entry.image;
        for (final row in entry.checked ?? const <List<String>>[]) {
          rows.add(
            _Row(row)
              ..checked = true
              ..saved = true,
          );
        }
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (form.currentContext != null) {
        Scrollable.ensureVisible(form.currentContext!);
      }
    });
  }

  Widget button(String label, VoidCallback action) => OutlinedButton(
    onPressed: busy || !widget.active() ? null : action,
    child: Text(label),
  );
  @override
  Widget build(BuildContext context) {
    if (covered) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Divider(),
        Text(
          report ? '检查报告整理' : '备孕资料夹',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        if (report)
          const Text('只在本人本机识别和保存，不上传、不诊断。请逐行对照原图，漏项可手填，暂停后保留。')
        else
          const Text('仅本人本机可见，暂停后保留。复查日期只作记录，不提醒、不推断怀孕，不提供诊疗建议。'),
        if (message != null) Text(message!),
        if (folder == null)
          button(report ? '打开检查报告' : '打开资料夹', load)
        else if (editing) ...[
          Text(index == null ? '新增资料' : '更正资料', key: form),
          for (var i = 0; i < (report ? 1 : input.length); i++)
            TextField(
              key: ValueKey('prep$i'),
              controller: input[i],
              enabled: !busy,
              enableSuggestions: false,
              autocorrect: false,
              enableIMEPersonalizedLearning: false,
              maxLength: 500,
              maxLines: i == 6 || i == 0 ? 3 : 1,
              decoration: InputDecoration(
                labelText: report ? "待问问题（选填）" : PreparationRecord.labels[i],
              ),
            ),
          if (report)
            const Text('选择一张 PNG 或 JPEG，最多 4 MB。仅提取前 20 条完整单行，识别可能有误。')
          else
            const Text('检验请手动核对项目、数值、单位及来源。报告须注明来源，支持 PNG 或 JPEG，单张最多 4 MB。'),
          if (image.isNotEmpty) ...[
            _Original(image),
            if (!report) button('移除所附报告', () => setState(() => image = '')),
          ],
          if (report && image.isNotEmpty) ...[
            for (final (i, r) in rows.indexed)
              Column(
                key: ObjectKey(r),
                children: [
                  for (var j = 0; j < 3; j++)
                    TextFormField(
                      key: ValueKey('row$i-$j'),
                      initialValue: r.values[j],
                      enabled: !busy,
                      enableSuggestions: false,
                      autocorrect: false,
                      enableIMEPersonalizedLearning: false,
                      maxLength: 100,
                      decoration: InputDecoration(
                        labelText: ['项目', '数值', '单位'][j],
                      ),
                      onChanged: (v) => setState(() {
                        r.values[j] = v.trim();
                        r.checked = false;
                      }),
                    ),
                  CheckboxListTile(
                    value: r.checked,
                    title: Text('已核对第 ${i + 1} 项'),
                    onChanged: busy
                        ? null
                        : (v) => setState(() => r.checked = v == true),
                  ),
                  button(
                    '移除第 ${i + 1} 项',
                    () => setState(() => rows.remove(r)),
                  ),
                ],
              ),
            if (rows.length < 20)
              button(
                '手动添加项目',
                () => setState(() => rows.add(_Row(['', '', '']))),
              ),
            Text(
              '将保存原图、待问问题和 ${rows.where((r) => r.checked).length} 个已核对项目。未勾选内容将丢弃，不进入趋势。',
            ),
          ],
          if (!report || image.isEmpty)
            button(image.isEmpty ? '选择原报告' : '替换原报告', pick),
          FilledButton(
            onPressed: busy || !widget.active() || (report && image.isEmpty)
                ? null
                : () => load(save: true),
            child: const Text('保存资料'),
          ),
          button('取消填写', () => setState(reset)),
        ] else ...[
          button(report ? '添加检查报告' : '添加资料', edit),
          if (folder!.records.isEmpty) const Text('尚未添加资料'),
          for (final (i, entry) in folder!.records.indexed) ...[
            const Divider(),
            for (final (n, value) in entry.fields.indexed)
              if (value.isNotEmpty)
                Text(
                  '${report ? "待问问题" : PreparationRecord.labels[n]} · $value',
                ),
            if (report) ...[
              if (entry.checked!.isEmpty) const Text('已留原图，暂无核对值'),
              for (final row in entry.checked!) Text('已核对 · ${row.join(" ")}'),
            ],
            if (entry.image.isNotEmpty) ...[
              button(
                viewing == i ? '收起原报告' : '查看原报告',
                () => setState(() => viewing = viewing == i ? null : i),
              ),
              if (viewing == i) _Original(entry.image),
            ],
            if (removing == i) ...[
              const Text('同时删除所附原报告，无法恢复。不会删除相册中的文件。'),
              button('确认删除资料', () => load(delete: true)),
              button('保留资料', () => setState(() => removing = null)),
            ] else ...[
              button('更正资料', () => edit(i)),
              button('删除资料', () => setState(() => removing = i)),
            ],
          ],
        ],
      ],
    );
  }
}

// Keep the original out of Flutter's shared image cache.
class _Original extends StatefulWidget {
  _Original(this.data) : super(key: ObjectKey(data));
  final String data;
  @override
  State<_Original> createState() => _Preview();
}

class _Preview extends State<_Original> {
  ui.Image? image;
  bool failed = false;
  @override
  void initState() {
    super.initState();
    decodePhoto(base64Decode(widget.data), preview: false).then(
      (value) {
        if (mounted) {
          setState(() => image = value);
        } else {
          value.dispose();
        }
      },
      onError: (_) {
        if (mounted) setState(() => failed = true);
      },
    );
  }

  @override
  void dispose() {
    image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => failed
      ? const Text('无法读取原报告')
      : SizedBox(
          height: 280,
          child: InteractiveViewer(
            maxScale: 8,
            child: RawImage(image: image, fit: BoxFit.contain),
          ),
        );
}

class _Row {
  _Row(List<String> input) : values = List.of(input);
  final List<String> values;
  bool checked = false, saved = false;
}

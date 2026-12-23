import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:material_ui/material_ui.dart';

import 'backup_manifest.dart';
import 'diary_store.dart';

// A user-carried checklist, never a credential or a recovery authorization.
String _check(String owner, String stamp) => sha256
    .convert(utf8.encode(jsonEncode(['V1', owner, stamp])))
    .toString()
    .substring(0, 12);
String videoCode(String owner, Map<String, dynamic> row) {
  final stamp =
      (SourceManifest()..personal({...row, 'version': row['version'] ?? 0}))
          .code('video', owner, '个人');
  return '$stamp.${_check(owner, stamp)}';
}

List<String> missingVideos(String owner, String source, Set<String> present) {
  final codes = source.trim().split(RegExp(r'\s+')).toSet();
  for (final code in codes) {
    final stamp = code.split('.').first;
    if (!RegExp(r'^YY1-[\w-]{43}$').hasMatch(stamp) ||
        code != '$stamp.${_check(owner, stamp)}') {
      throw const FormatException();
    }
  }
  return codes.difference(present).toList();
}

Future<({Set<String> present, List<String> lines})> readVideos(
  String owner,
  bool Function() valid,
) async {
  final present = <String>{}, lines = <String>[];
  for (final row in await diaryRows(owner)) {
    if (!valid()) throw StateError("cancelled");
    if (row['author'] != owner ||
        row['video'] == null ||
        row.containsKey('trashedAt') ||
        row.containsKey('revoked') ||
        row.containsKey('expiresAt') ||
        row['draft'] == true ||
        row['viewOnly'] == true) {
      continue;
    }
    final code = videoCode(owner, row);
    try {
      await backupClip(owner, row, (_) async {});
      present.add(code);
    } on FormatException {
      lines.add('视频原件缺失或损坏 · ${code.substring(4, 12)}');
    }
  }
  return (present: present, lines: lines);
}

class OriginalList extends StatefulWidget {
  const OriginalList({super.key, required this.owner, required this.active});
  final String owner;
  final bool Function() active;
  @override
  State<OriginalList> createState() => _OriginalListState();
}

class _OriginalListState extends State<OriginalList>
    with WidgetsBindingObserver {
  final input = TextEditingController();
  String result = '';
  String codes = '';
  bool busy = false;
  int epoch = 0;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    input.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      epoch++;
      input.clear();
      setState(() {
        codes = '';
        result = '';
        busy = false;
      });
    }
  }

  Future<void> inspect() async {
    final owner = widget.owner, source = input.text.trim();
    final turn = ++epoch;
    bool valid() => mounted && turn == epoch && widget.active();
    setState(() {
      busy = true;
      result = '';
      codes = '';
    });
    String message, output = '';
    try {
      final (:present, :lines) = await readVideos(owner, valid);
      if (source.isEmpty) {
        output = present.join('\n');
        message = [
          ...lines,
          if (present.isEmpty)
            '未找到可读视频。没有原机清单，无法判断换机缺件。'
          else
            '本机读回一致 ${present.length} 段 · 换机前请单独保管下列核对码',
        ].join('\n');
      } else {
        final missing = missingVideos(owner, source, present);
        message = [
          '换机缺件 ${missing.length}',
          for (final code in missing)
            '视频原件缺失 · ${code.substring(4, 12)} · 仅本机或仅有预览均无法恢复原片',
        ].join('\n');
      }
    } on FormatException {
      message = '清单不完整或账号不符，请核对原机记录';
    } catch (_) {
      message = '读取失败，请重试';
    }
    if (valid()) {
      setState(() {
        result = message;
        codes = output;
        busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) => ExpansionTile(
    title: const Text('换机核对视频原件'),
    children: [
      const Text(
        '原机留空生成清单，新机粘贴本人保存的核对码，每行一段。只在本机比对，不上传清单。没有原机清单时无法推断缺件。核对码不能授权恢复。',
      ),
      TextField(
        controller: input,
        maxLines: 3,
        enabled: !busy,
        autocorrect: false,
        enableSuggestions: false,
        onChanged: (_) => setState(() {
          result = '';
          codes = '';
        }),
        decoration: const InputDecoration(labelText: '原机视频核对码'),
      ),
      TextButton(
        onPressed: busy ? null : inspect,
        child: const Text('核对本机原件 / 重试'),
      ),
      if (result.isNotEmpty) SelectableText(result),
      if (codes.isNotEmpty) SelectableText(codes),
    ],
  );
}

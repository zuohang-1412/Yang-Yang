import '../app/design.dart';

import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:material_ui/material_ui.dart';

// Treat calendar fields as UTC to avoid 23/25-hour local days.
int? daysSince(String input, DateTime now) {
  final day = DateTime.tryParse('${input}T00:00:00Z');
  if (day == null ||
      day.year < 1 ||
      day.toIso8601String().split('T').first != input) {
    return null;
  }
  final n = DateTime.utc(now.year, now.month, now.day).difference(day).inDays;
  return n < 0 ? null : n;
}

const _vault = FlutterSecureStorage(
  iOptions: IOSOptions(
    accessibility: KeychainAccessibility.unlocked_this_device,
  ),
);
String _key(String owner, String kind) =>
    'anniversary.${sha256.convert(utf8.encode(owner))}.$kind';
Future<String?> anniversary(String owner, String kind) =>
    _vault.read(key: _key(owner, kind));

class Anniversaries extends StatefulWidget {
  const Anniversaries({super.key, required this.owner, required this.verify});
  final String owner;
  final Future<bool> Function() verify;
  @override
  State<Anniversaries> createState() => _AnniversariesState();
}

class _AnniversariesState extends State<Anniversaries> {
  final dates = <String, String?>{};
  final input = TextEditingController();
  String kind = '相识', message = '';
  bool busy = true;
  late final Timer timer;
  @override
  void initState() {
    super.initState();
    load();
    timer = Timer.periodic(const Duration(minutes: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    timer.cancel();
    input.dispose();
    super.dispose();
  }

  Future<void> load() async {
    try {
      for (final name in ['相识', '领证']) {
        dates[name] = await anniversary(widget.owner, name);
      }
      if (mounted) {
        setState(() {
          input.text = dates[kind] ?? '';
          busy = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => message = '读取失败，请重新打开');
    }
  }

  Future<void> save() async {
    final value = input.text.trim();
    if (daysSince(value, DateTime.now()) == null) {
      setState(() => message = '请按 YYYY-MM-DD 填写今天或之前的有效日期');
      return;
    }
    setState(() {
      busy = true;
      message = '';
    });
    try {
      if (!await widget.verify() || !mounted) return;
      await _vault.write(key: _key(widget.owner, kind), value: value);
      if (mounted) {
        setState(() {
          dates[kind] = value;
          message = '已保存到本机';
        });
      }
    } catch (_) {
      if (mounted) setState(() => message = '保存失败，请重试');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Landscape(
        asset: 'sea',
        color: Leaf.cream,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Mark(Icons.favorite_rounded, tint: Leaf.blush, tone: Leaf.clay),
            SizedBox(height: 18),
            Text('我们的纪念日', style: Leaf.title),
          ],
        ),
      ),
      const SizedBox(height: 18),
      for (final entry in dates.entries)
        if (entry.value != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Surface(
              child: Text(
                '${entry.key}日 · ${entry.value} · 已过 ${daysSince(entry.value!, DateTime.now()) ?? "—"} 天',
              ),
            ),
          ),
      SegmentedButton<String>(
        segments: const [
          ButtonSegment(value: '相识', label: Text('相识日')),
          ButtonSegment(value: '领证', label: Text('领证日')),
        ],
        selected: {kind},
        onSelectionChanged: busy
            ? null
            : (s) => setState(() {
                kind = s.single;
                input.text = dates[kind] ?? '';
                message = '';
              }),
      ),
      const SizedBox(height: 18),
      TextField(
        controller: input,
        enabled: !busy,
        decoration: InputDecoration(labelText: '$kind日（YYYY-MM-DD）'),
        onChanged: (_) => setState(() => message = ''),
      ),
      const SizedBox(height: 14),
      FilledButton(onPressed: busy ? null : save, child: const Text('保存纪念日')),
      if (message.isNotEmpty) Text(message),
    ],
  );
}

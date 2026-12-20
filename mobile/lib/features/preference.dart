import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:material_ui/material_ui.dart';

class PreferenceBox extends StatefulWidget {
  const PreferenceBox({
    super.key,
    required this.owner,
    required this.space,
    required this.label,
    required this.check,
    this.clock = DateTime.now,
  });
  final String owner, space, label;
  final Future<bool> Function() check;
  final DateTime Function() clock;
  @override
  State<PreferenceBox> createState() => _PreferenceState();
}

class _PreferenceState extends State<PreferenceBox> {
  static const storage = FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.unlocked_this_device,
    ),
  );
  String get slot =>
      'yangyang.development.preference.${widget.owner}.${widget.space}';
  final input = TextEditingController();
  bool opened = false, busy = false, allowed = false, proxy = false;
  String? saved, temporary, error;
  int? days;
  Timer? expiry;
  @override
  void dispose() {
    expiry?.cancel();
    input.dispose();
    super.dispose();
  }

  Future<void> refresh({bool confirm = false}) async {
    if (busy) return;
    setState(() {
      opened = busy = true;
      error = saved = null;
      allowed = false;
    });
    expiry?.cancel();
    try {
      final eligible = await widget.check();
      if (!mounted) return;
      if (!eligible) {
        days = null;
        return;
      }
      allowed = true;
      if (confirm && !proxy && days != null && input.text.trim().isNotEmpty) {
        final end = widget.clock().toUtc().add(Duration(days: days!));
        await storage.write(
          key: slot,
          value: jsonEncode({
            'content': input.text.trim(),
            'until': end.toIso8601String(),
            'days': days,
            'source': '本人输入',
            'purpose': '安排建议',
            'owner': widget.owner,
            'space': widget.space,
          }),
        );
        if (!mounted) return;
        days = null;
        input.clear();
        temporary = null;
        if (!await widget.check() || !mounted) {
          allowed = false;
          return;
        }
      }
      final raw = await storage.read(key: slot);
      if (!mounted || raw == null) return;
      final data = jsonDecode(raw) as Map<String, dynamic>;
      if (data['owner'] != widget.owner || data['space'] != widget.space) {
        throw const FormatException();
      }
      final end = DateTime.parse(data['until'] as String);
      final left = end.difference(widget.clock());
      if (left <= Duration.zero) {
        await storage.delete(key: slot);
        return;
      }
      saved =
          "已记住：${data['content']}\n到期：${end.toLocal().toString().split('.').first}";
      expiry = Timer(left, refresh);
    } catch (_) {
      days = null;
      allowed = false;
      error = '无法核对本机偏好，请重试。';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!opened) {
      return OutlinedButton(onPressed: refresh, child: const Text('我的偏好'));
    }
    if (busy) return const Text('正在核对偏好…');

    if (days != null && allowed) {
      return Column(
        children: [
          Text(
            '内容：${input.text.trim()}\n来源：本人输入\n用途：安排建议\n空间：${widget.label} · 仅本人可见\n期限：确认后 $days 天\n仅保存在本机，不外发。',
          ),
          FilledButton(
            onPressed: () => refresh(confirm: true),
            child: const Text('确认保存在本机'),
          ),
          TextButton(
            onPressed: () => setState(() => days = null),
            child: const Text('取消'),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('我的偏好 · 默认仅本次使用'),
        if (error != null) TextButton(onPressed: refresh, child: Text(error!)),
        Wrap(
          children: [
            for (final value in [false, true])
              ChoiceChip(
                label: Text(value ? '代记' : '本人'),
                selected: proxy == value,
                onSelected: (_) => setState(() {
                  proxy = value;
                  input.clear();
                  temporary = null;
                }),
              ),
          ],
        ),
        if (proxy || !allowed) const Text('代记或未核实成年资格时仅本次使用。'),
        if (!proxy && saved != null) Text(saved!),
        TextField(
          controller: input,
          maxLength: 100,
          enableSuggestions: false,
          autocorrect: false,
          decoration: const InputDecoration(labelText: '输入安排偏好'),
          onChanged: (_) => setState(() => temporary = null),
        ),
        Wrap(
          children: [
            TextButton(
              onPressed: input.text.trim().isEmpty
                  ? null
                  : () => setState(() {
                      temporary = input.text.trim();
                      input.clear();
                    }),
              child: const Text('仅本次使用'),
            ),
            if (!proxy && allowed && saved == null)
              for (final n in [1, 7])
                OutlinedButton(
                  onPressed: input.text.trim().isEmpty
                      ? null
                      : () => setState(() => days = n),
                  child: Text('保存 $n 天'),
                ),
          ],
        ),
        if (temporary != null) Text('本次安排参考：$temporary'),
      ],
    );
  }
}

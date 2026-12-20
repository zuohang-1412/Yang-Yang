import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';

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
  bool forgetting = false, legacyRemoved = false;
  Future<String?> epoch({bool renew = false}) async {
    final token = renew ? const Uuid().v4() : null;
    final value = await const MethodChannel('yangyang/epoch')
        .invokeMethod<String>('epoch', {
          'id': const Uuid().v5(Namespace.url.value, slot),
          'token': ?token,
        });
    if (renew && value != token) throw const FormatException();
    return value;
  }

  Future<void> invalidate() async {
    await epoch(renew: true);
    await storage.delete(key: slot);
  }

  Future<String?> active() async {
    final raw = await storage.read(key: slot);
    if (raw == null) return null;
    final data = jsonDecode(raw) as Map<String, dynamic>;
    if (data['owner'] != widget.owner || data['space'] != widget.space) {
      throw const FormatException();
    }
    if (data['epoch'] == null || data['epoch'] != await epoch()) {
      await storage.delete(key: slot);
      legacyRemoved = data['epoch'] == null;
      return null;
    }
    if (!DateTime.parse(data['until'] as String).isAfter(widget.clock())) {
      await invalidate();
      return null;
    }
    return raw;
  }

  final input = TextEditingController();
  bool opened = false, busy = false, allowed = false, proxy = false;
  String? saved, temporary, error;
  String? snapshot, content, suggestion;
  bool correcting = false;
  bool get candidate =>
      !proxy &&
      allowed &&
      saved == null &&
      RegExp(r'^我(喜欢|习惯|偏好).+').hasMatch(temporary ?? '');
  String get source => candidate ? '本人本次输入（助手建议）' : '本人输入';
  int? days;
  Timer? expiry;
  @override
  void dispose() {
    expiry?.cancel();
    input.dispose();
    super.dispose();
  }

  Future<void> refresh({
    bool confirm = false,
    bool suggest = false,
    bool forget = false,
  }) async {
    if (busy) return;
    final previous = snapshot;
    final replace = correcting && confirm;
    setState(() {
      if (correcting && !confirm) input.clear();
      legacyRemoved = forgetting = correcting = false;
      snapshot = content = suggestion = null;
      opened = busy = true;
      error = saved = null;
      allowed = false;
    });
    expiry?.cancel();
    try {
      if (forget) {
        input.clear();
        temporary = null;
      }
      final eligible = await widget.check();
      if (!mounted) return;
      final current = await active();
      if (!mounted) return;
      if (!eligible) {
        days = null;
        return;
      }
      allowed = true;
      if (forget) {
        if (current != null) {
          if (current != previous || proxy) throw const FormatException();
          await invalidate();
        }
        return;
      }
      if (replace) {
        if (current == null || current != previous || proxy) {
          throw const FormatException();
        }
        final data = jsonDecode(current) as Map<String, dynamic>;
        if (DateTime.parse(data['until'] as String).isAfter(widget.clock())) {
          data['content'] = input.text.trim();
          data['source'] = '本人更正';
          await storage.write(key: slot, value: jsonEncode(data));
          if (!mounted) return;
          if (!await widget.check() || !mounted) {
            allowed = false;
            return;
          }
        }
      } else if (confirm &&
          !proxy &&
          days != null &&
          input.text.trim().isNotEmpty) {
        if (current != null) throw const FormatException();
        final generation = await epoch(renew: true);
        if (!mounted) return;
        final end = widget.clock().toUtc().add(Duration(days: days!));
        await storage.write(
          key: slot,
          value: jsonEncode({
            'epoch': generation,
            'content': input.text.trim(),
            'until': end.toIso8601String(),
            'days': days,
            'source': source,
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
      final raw = await active();
      if (!mounted || raw == null) return;
      final data = jsonDecode(raw) as Map<String, dynamic>;
      if (data['owner'] != widget.owner || data['space'] != widget.space) {
        throw const FormatException();
      }
      final end = DateTime.parse(data['until'] as String);
      final left = end.difference(widget.clock());
      if (left <= Duration.zero) {
        await invalidate();
        return;
      }
      snapshot = raw;
      content = data['content'] as String;
      if (suggest) suggestion = content;
      saved =
          "已记住：${data['content']}\n来源：${data['source']}\n用途：安排建议 · ${widget.label} · 仅本人可见\n到期：${end.toLocal().toString().split('.').first}";
      expiry = Timer(left, refresh);
    } catch (_) {
      days = null;
      allowed = false;
      error = '无法核对本机偏好，请重试。';
    } finally {
      if (replace && mounted) {
        input.clear();
        temporary = null;
      }
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!opened) {
      return OutlinedButton(onPressed: refresh, child: const Text('我的偏好'));
    }
    if (busy) return const Text('正在核对偏好…');

    if (forgetting) {
      return Column(
        children: [
          Text('$saved\n忘记后将移除本机偏好和相关建议，原记录和已定日程保留。'),
          FilledButton(
            onPressed: () => refresh(forget: true),
            child: const Text('确认忘记'),
          ),
          TextButton(
            onPressed: () => setState(() => forgetting = false),
            child: const Text('取消'),
          ),
        ],
      );
    }
    if ((correcting || days != null) && allowed) {
      return Column(
        children: [
          Text(
            correcting
                ? '$saved\n更正为：${input.text.trim()}\n来源：本人更正 · 原期限不变，仅保存在本机。只影响新建议，已定日程和原记录不变。'
                : '内容：${input.text.trim()}\n来源：$source\n用途：安排建议\n空间：${widget.label} · 仅本人可见\n期限：确认后 $days 天\n仅保存在本机，不外发。',
          ),
          FilledButton(
            onPressed: () => refresh(confirm: true),
            child: Text(correcting ? '确认更正' : '确认保存在本机'),
          ),
          TextButton(
            onPressed: () => setState(() {
              if (correcting || candidate) input.clear();
              correcting = false;
              days = null;
            }),
            child: const Text('取消'),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('我的偏好 · 默认仅本次使用'),
        if (legacyRemoved && allowed && !proxy)
          const Text('旧版偏好已失效。如需继续使用，请重新输入并确认保存。'),
        if (error != null) TextButton(onPressed: refresh, child: Text(error!)),
        Wrap(
          children: [
            for (final value in [false, true])
              ChoiceChip(
                label: Text(value ? '代记' : '本人'),
                selected: proxy == value,
                onSelected: (_) => setState(() {
                  suggestion = null;
                  proxy = value;
                  input.clear();
                  temporary = null;
                }),
              ),
          ],
        ),
        if (proxy || !allowed) const Text('代记或未核实成年资格时仅本次使用。'),
        if (!proxy && saved != null) ...[
          Text(saved!),
          TextButton(
            onPressed: () => refresh(suggest: true),
            child: const Text('生成新建议'),
          ),
          if (suggestion != null) Text('建议安排：$suggestion'),
          Wrap(
            children: [
              if (suggestion != null)
                TextButton(
                  onPressed: () => setState(() => suggestion = null),
                  child: const Text('停止建议'),
                ),
              TextButton(
                onPressed: () => setState(() => forgetting = true),
                child: const Text('忘记偏好'),
              ),
            ],
          ),
        ],
        if (candidate) ...[
          Text('建议记住：$temporary\n默认仅本次使用。只可保存自己的偏好。'),
          Wrap(
            children: [
              for (final action in ['忽略', '拒绝'])
                TextButton(
                  onPressed: () => setState(() => temporary = null),
                  child: Text(action),
                ),
            ],
          ),
        ],
        TextField(
          controller: input,
          maxLength: 100,
          enableSuggestions: false,
          autocorrect: false,
          decoration: InputDecoration(
            labelText: !proxy && saved != null ? '输入新的安排偏好' : '输入安排偏好',
          ),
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
            if (!proxy && saved != null)
              OutlinedButton(
                onPressed:
                    input.text.trim().isEmpty || input.text.trim() == content
                    ? null
                    : () => setState(() => correcting = true),
                child: const Text('更正偏好'),
              ),
            if (!proxy && allowed && saved == null)
              for (final n in [1, 7, 365])
                OutlinedButton(
                  onPressed: !candidate && input.text.trim().isEmpty
                      ? null
                      : () => setState(() {
                          if (candidate) input.text = temporary!;
                          days = n;
                        }),
                  child: Text(n == 365 ? '长期保存（365 天）' : '保存 $n 天'),
                ),
          ],
        ),
        if (!candidate && temporary != null) Text('本次安排参考：$temporary'),
      ],
    );
  }
}

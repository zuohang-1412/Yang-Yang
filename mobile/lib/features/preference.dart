import 'package:yangyang/app/design.dart';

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
    this.assistantEnabled = true,
    this.permissionsOnly = false,
    this.onRefresh,
    this.clock = DateTime.now,
  });
  final bool assistantEnabled;
  final bool permissionsOnly;
  final ValueChanged<bool>? onRefresh;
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
  static const categories = ['个人偏好', '生活习惯', '阶段目标', '家庭习惯', '临时记忆'];
  int category = 0;
  bool editing = false, viewOnly = false, draftView = false;
  final pending = <int, String>{};
  final due = <int>[];
  String get slot => keyFor(category);
  String keyFor(int index) =>
      'yangyang.development.preference.${widget.owner}.${widget.space}${index == 0 ? '' : '.c$index'}';
  bool forgetting = false, legacyRemoved = false;
  Future<String?> epoch({String? key, bool renew = false}) async {
    final token = renew ? const Uuid().v4() : null;
    final value = await const MethodChannel('yangyang/epoch')
        .invokeMethod<String>('epoch', {
          'id': const Uuid().v5(Namespace.url.value, key ?? slot),
          'token': ?token,
        });
    if (renew && value != token) throw const FormatException();
    return value;
  }

  Future<void> invalidate([String? key]) async {
    await epoch(key: key, renew: true);
    await storage.delete(key: key ?? slot);
  }

  Future<String?> active(int index) async {
    final slot = keyFor(index);
    final raw = await storage.read(key: slot);
    if (raw == null) return null;
    final data = jsonDecode(raw) as Map<String, dynamic>;
    if (data['owner'] != widget.owner || data['space'] != widget.space) {
      throw const FormatException();
    }
    if (data['epoch'] == null || data['epoch'] != await epoch(key: slot)) {
      if (widget.permissionsOnly) return null;
      await storage.delete(key: slot);
      legacyRemoved |= data['epoch'] == null;
      return null;
    }
    if (!DateTime.parse(data['until'] as String).isAfter(widget.clock())) {
      if (widget.permissionsOnly) return null;
      await invalidate(slot);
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

  Map<int, String>? preview;
  final generations = <int, String?>{};

  Future<bool> unchanged(int i, String? expected) async =>
      await active(i) == expected &&
      await epoch(key: keyFor(i)) == generations[i];
  String? notice;

  Future<void> clearScope(Map<int, String> expected) async {
    for (var i = 0; i < categories.length; i++) {
      if (!mounted) return;
      if (!await unchanged(i, expected[i])) {
        notice = '记忆已变化，请重新预览。';
        return;
      }
    }
    if (!mounted || proxy || !await widget.check() || !mounted) {
      allowed = false;
      return;
    }
    pending.clear();
    input.clear();
    temporary = null;
    notice = '未全部清空，请重新预览后重试。';
    for (var i = 0; i < categories.length; i++) {
      if (!mounted || !await widget.check() || !mounted) {
        allowed = false;
        return;
      }
      if (!await unchanged(i, expected[i]) || !mounted) return;
      // A missing body may still have a restorable generation.
      if (expected.containsKey(i)) {
        await invalidate(keyFor(i));
      } else {
        await epoch(key: keyFor(i), renew: true);
      }
    }
    for (var i = 0; i < categories.length; i++) {
      if (!mounted || await storage.read(key: keyFor(i)) != null) return;
    }
    if (!mounted || !await widget.check() || !mounted) {
      allowed = false;
      return;
    }
    notice = null;
  }

  Future<void> refresh({
    bool inspect = false,
    bool clear = false,
    bool confirm = false,
    bool suggest = false,
    bool forget = false,
  }) async {
    if (busy) return;
    widget.onRefresh?.call(true);
    final expected = preview;
    preview = null;
    notice = null;
    final scope = <int, String>{};
    final previous = snapshot;
    final adjust = editing && confirm;
    final replace = (correcting || editing) && confirm;
    editing = false;
    if (!adjust && !confirm) days = null;
    due.clear();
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
      final current = await active(category);
      if (!mounted) return;
      if (!eligible) {
        days = null;
        return;
      }
      allowed = true;
      if (clear) {
        await clearScope(expected!);
        if (!mounted || !allowed) return;
      } else if (forget) {
        if (current != null) {
          if (current != previous || proxy) throw const FormatException();
          await invalidate(slot);
        }
      } else if (replace) {
        if (current == null || current != previous || proxy) {
          throw const FormatException();
        }
        final data = jsonDecode(current) as Map<String, dynamic>;
        if (DateTime.parse(data['until'] as String).isAfter(widget.clock())) {
          if (adjust) {
            data['purpose'] = draftView ? '仅查看' : '安排建议';
            if (days != null) {
              data['days'] = days;
              data['until'] = widget
                  .clock()
                  .toUtc()
                  .add(Duration(days: days!))
                  .toIso8601String();
            }
            days = null;
          } else {
            data['content'] = input.text.trim();
            data['source'] = '本人更正';
          }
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
      final raw = await active(category);
      if (eligible && !proxy) {
        Duration? next;
        for (var i = 0; i < categories.length; i++) {
          final item = i == category ? raw : await active(i);
          if (!mounted) return;
          if (inspect) generations[i] = await epoch(key: keyFor(i));
          if (item == null) continue;
          scope[i] = item;
          final remaining = DateTime.parse(jsonDecode(item)['until'] as String)
              .difference(widget.clock());
          const day = Duration(days: 1);
          if (remaining <= day) due.add(i);
          final delay = remaining <= day ? remaining : remaining - day;
          if (next == null || delay < next) next = delay;
        }
        if (inspect) preview = scope;
        if (clear) {
          notice ??= scope.isEmpty ? '已清空当前空间的记忆及关联提示。' : '发现新记忆，请重新预览。';
        }
        if (next != null) expiry = Timer(next, refresh);
      }
      if (!mounted || raw == null) return;
      final data = jsonDecode(raw) as Map<String, dynamic>;
      if (data['owner'] != widget.owner || data['space'] != widget.space) {
        throw const FormatException();
      }
      final end = DateTime.parse(data['until'] as String);
      final left = end.difference(widget.clock());
      if (left <= Duration.zero) {
        await invalidate(slot);
        return;
      }
      snapshot = raw;
      content = data['content'] as String;
      viewOnly = data['purpose'] != '安排建议';
      if (suggest && !viewOnly) suggestion = content;
      saved =
          "已记住：${data['content']}\n来源：${data['source']}\n用途：${data['purpose']} · ${widget.label} · 仅本人可见\n到期：${end.toLocal().toString().split('.').first}";
    } catch (_) {
      preview = null;
      days = null;
      allowed = false;
      error = '无法核对本机偏好，请重试。';
    } finally {
      if (!allowed) {
        if (mounted && pending.containsKey(category)) input.clear();
        pending.clear();
        temporary = null;
      } else if (snapshot != null) {
        pending.remove(category);
      }
      if (replace && mounted) {
        input.clear();
        temporary = null;
      }
      if (mounted) {
        setState(() => busy = false);
        widget.onRefresh?.call(false);
      }
    }
  }

  void selectCategory(int index) {
    if (busy || !mounted) return;
    category = index;
    temporary = pending[index];
    input.clear();
    refresh();
  }

  String? grants;

  @override
  void initState() {
    super.initState();
    if (widget.permissionsOnly) inspectGrants();
  }

  Future<void> inspectGrants() async {
    final rows = <String>[];
    DateTime? nearest;
    try {
      if (!await widget.check() || !mounted) throw StateError('unavailable');
      for (var i = 0; i < categories.length; i++) {
        final item = await active(i);
        if (!mounted) return;
        if (item == null) continue;
        final data = jsonDecode(item);
        final until = DateTime.parse(data['until'] as String);
        if (nearest == null || until.isBefore(nearest)) nearest = until;
        final use = data['purpose'] == '安排建议' ? '安排建议' : '仅查看';
        rows.add(
          '${categories[i]} · 本人已确认 · $use · 至 ${until.toLocal().toString().split('.').first}',
        );
      }
      if (!await widget.check() || !mounted) throw StateError('unavailable');
      if (nearest != null) {
        expiry = Timer(nearest.difference(widget.clock()), () {
          setState(() => grants = null);
          inspectGrants();
        });
      }
      final stamp = widget.clock().toLocal().toString().split('.').first;
      final status = rows.isEmpty ? '暂无有效偏好授权' : rows.join('\n');
      setState(() => grants = '核验于 $stamp\n$status');
    } catch (_) {
      if (mounted) setState(() => grants = '无法核对偏好授权');
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.permissionsOnly) {
      return ListTile(
        title: Text('本机偏好 · ${widget.label} · 仅本人'),
        subtitle: Text(grants ?? '正在核对授权…'),
      );
    }
    if (!opened) {
      return Surface(
        padding: 0,
        child: ListTile(
          leading: const Icon(Icons.tune_rounded, color: Leaf.green),
          title: const Text('我的偏好'),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: refresh,
        ),
      );
    }
    if (busy) return const Text('正在核对偏好…');

    if (editing) {
      return Column(
        children: [
          Text('$saved\n${categories[category]} · 仅当前空间本人使用，不授权外发'),
          Wrap(
            children: [
              for (final v in [false, true])
                ChoiceChip(
                  label: Text(v ? '仅查看' : '用于安排建议'),
                  selected: draftView == v,
                  onSelected: (_) => setState(() => draftView = v),
                ),
            ],
          ),
          Wrap(
            children: [
              for (final n in <int?>[null, 1, 7, 365])
                ChoiceChip(
                  label: Text(n == null ? '保留原期限' : '改为 $n 天'),
                  selected: days == n,
                  onSelected: (_) => setState(() => days = n),
                ),
            ],
          ),
          const Text('更改期限从确认时重新计算。'),
          FilledButton(
            onPressed: () => refresh(confirm: true),
            child: const Text('确认调整'),
          ),
          TextButton(
            onPressed: () => setState(() {
              editing = false;
              days = null;
            }),
            child: const Text('取消'),
          ),
        ],
      );
    }
    if (preview case final items?) {
      return Column(
        children: [
          Text('清空本机 · ${widget.label} · 仅本人 · 全部五类（含旧备份）\n保留日记、待办等业务记录'),
          Text(
            items.isEmpty
                ? '没有已保存的记忆'
                : items.keys.map((i) => categories[i]).join('、'),
          ),
          Text(
            '将移除以上 ${items.length} 条记忆、关联检索结果、未执行建议及 ${pending.length} 条待确认内容。本页输入也会清除。原记录和已确认日程保留。',
          ),
          FilledButton(
            onPressed: () => refresh(clear: true),
            child: const Text('确认清空'),
          ),
          TextButton(onPressed: refresh, child: const Text('取消')),
        ],
      );
    }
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
                : '内容：${input.text.trim()}\n来源：$source\n用途：安排建议\n空间：${widget.label} · ${categories[category]} · 仅本人可见\n期限：确认后 $days 天\n仅保存在本机，不外发。',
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
        if (allowed && !proxy) ...[
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              PopupMenuButton<int>(
                itemBuilder: (_) => [
                  for (var i = 0; i < categories.length; i++)
                    PopupMenuItem(value: i, child: Text(categories[i])),
                ],
                onSelected: selectCategory,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Text('记忆中心 · ${categories[category]} · 切换类别 ▾'),
                ),
              ),
              TextButton(
                onPressed: () => refresh(inspect: true),
                child: const Text('清空记忆'),
              ),
            ],
          ),
          if (pending.isNotEmpty)
            Wrap(
              children: [
                const Text('待确认'),
                for (final i in pending.keys)
                  TextButton(
                    onPressed: () => selectCategory(i),
                    child: Text('核对${categories[i]}'),
                  ),
              ],
            ),
          if (due.isNotEmpty)
            Wrap(
              children: [
                const Text('即将到期（24 小时内）'),
                for (final i in due)
                  TextButton(
                    onPressed: () => selectCategory(i),
                    child: Text('查看${categories[i]}'),
                  ),
              ],
            ),
        ],
        if (legacyRemoved && allowed && !proxy)
          const Text('旧版偏好已失效。如需继续使用，请重新输入并确认保存。'),
        if (notice != null) Text(notice!),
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
                  pending.clear();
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
            onPressed: () => setState(() {
              editing = true;
              draftView = viewOnly;
            }),
            child: const Text('调整范围和期限'),
          ),
          if (widget.assistantEnabled && !viewOnly)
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
        if (widget.assistantEnabled && candidate) ...[
          Text(
            '待确认 · ${categories[category]} · 本人本次输入\n建议记住：$temporary\n默认仅本次使用。只可保存自己的偏好。',
          ),
          Wrap(
            children: [
              for (final action in ['忽略', '拒绝'])
                TextButton(
                  onPressed: () => setState(() {
                    temporary = null;
                    pending.remove(category);
                  }),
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
          onChanged: (_) => setState(() {
            temporary = null;
            pending.remove(category);
          }),
        ),
        Wrap(
          children: [
            TextButton(
              onPressed: input.text.trim().isEmpty
                  ? null
                  : () => setState(() {
                      temporary = input.text.trim();
                      if (widget.assistantEnabled && candidate) {
                        pending[category] = temporary!;
                      }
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
            if (widget.assistantEnabled && !proxy && allowed && saved == null)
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

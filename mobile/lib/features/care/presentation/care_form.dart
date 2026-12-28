import 'package:yangyang/app/design.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../../../api/client.g.dart';

String categoryTitle(String category) => category == 'sleep' ? '睡眠' : '饮食';
String accessTitle(String access) => access == 'record' ? '查看和代记' : '仅查看';
String roleTitle(String role) => switch (role) {
  'maternal_grandmother' => '姥姥',
  'maternal_grandfather' => '姥爷',
  'paternal_grandmother' => '奶奶',
  'paternal_grandfather' => '爷爷',
  'temporary' => '临时照护',
  _ => '长辈',
};
String careTime(String iso) {
  final date = DateTime.parse(iso).toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${date.month}月${date.day}日 ${two(date.hour)}:${two(date.minute)}';
}

class CareForm extends StatefulWidget {
  const CareForm({super.key, required this.child});
  final CareOption child;
  @override
  State<CareForm> createState() => _CareFormState();
}

class _CareFormState extends State<CareForm> {
  CareRecipient? _recipient;
  String _category = 'sleep', _access = 'view';
  DateTime? _scheduled;
  bool _today = false;
  DateTime? _history;
  bool get temporary =>
      widget.child.recipients.length == 1 &&
      widget.child.recipients.first.role == 'temporary';
  Future<void> chooseDate() async {
    final start = _scheduled ?? DateTime.now();
    final day = DateTime(start.year, start.month, start.day);
    final chosen = await showDatePicker(
      context: context,
      initialDate: day,
      firstDate: DateTime(day.year, day.month, day.day - 6),
      lastDate: day,
    );
    if (mounted && chosen != null) setState(() => _history = chosen);
  }

  Future<void> _pick() async {
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.now(),
    );
    if (!mounted || time == null) return;
    _history = null;
    final n = DateTime.now();
    final day = DateTime(n.year, n.month, n.day, time.hour, time.minute);
    setState(
      () => _scheduled = day.isBefore(n)
          ? DateTime(n.year, n.month, n.day + 1, time.hour, time.minute)
          : day,
    );
  }

  int _hours = 1;
  CareRequest? _preview;

  void _prepare() {
    final now = (_scheduled ?? DateTime.now()).toUtc();
    final start = DateTime.utc(
      now.year,
      now.month,
      now.day,
      now.hour,
      now.minute,
    );
    final d = start.toLocal();
    setState(
      () => _preview = CareRequest(
        familyId: widget.child.familyId,
        rosterVersion: widget.child.rosterVersion,
        childRef: widget.child.childRef,
        recipientRef: _recipient!.memberRef,
        access: _access,
        category: _category,
        historyMs:
            _history?.millisecondsSinceEpoch ??
            (_today
                ? DateTime(d.year, d.month, d.day).millisecondsSinceEpoch
                : start.millisecondsSinceEpoch),
        startsAt: start.toIso8601String(),
        endsAt: start.add(Duration(hours: _hours)).toIso8601String(),
        requestId: const Uuid().v4(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final child = widget.child;
    final preview = _preview;
    final person = _recipient;
    const heading = TextStyle(fontSize: 18, fontWeight: FontWeight.bold);
    return Scaffold(
      appBar: AppBar(title: Text(preview == null ? '设置照护范围' : '授权前预览')),
      body: SafeArea(
        top: false,
        child: SingleChildScrollView(
          key: ValueKey(preview == null),
          padding: const EdgeInsets.all(22),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Note(
                Icons.volunteer_activism_outlined,
                '照护对象 · ${child.childName}',
                title: '${child.familyName} · 档案 ${child.childNumber}',
                tone: Leaf.clay,
                tint: Leaf.blush,
              ),
              if (person != null && person.role != 'temporary')
                Text(
                  '长辈邀请尾号 ${person.invitationTail}',
                  style: const TextStyle(height: 1.6),
                ),
              const SizedBox(height: 22),
              if (preview == null) ...[
                const Text('邀请谁来照护？', style: heading),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final p in child.recipients)
                      ChoiceChip(
                        label: Text('${p.nickname} · ${roleTitle(p.role)}'),
                        selected: p == _recipient,
                        onSelected: (_) => setState(() => _recipient = p),
                      ),
                  ],
                ),
                if (person != null) Text('接收人 ID · ${person.yangyangId}'),
                const SizedBox(height: 18),
                const Text('允许哪类记录？每类单独邀请', style: heading),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final c in ['sleep', 'food'])
                      ChoiceChip(
                        label: Text(categoryTitle(c)),
                        selected: _category == c,
                        onSelected: (_) => setState(() => _category = c),
                      ),
                  ],
                ),
                const SizedBox(height: 18),
                const Text('允许的操作', style: heading),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final a in ['view', 'record'])
                      ChoiceChip(
                        label: Text(accessTitle(a)),
                        selected: _access == a,
                        onSelected: (_) => setState(() => _access = a),
                      ),
                  ],
                ),
                const SizedBox(height: 18),
                const Text('操作时段', style: heading),
                Wrap(
                  children: [
                    ChoiceChip(
                      label: const Text('现在开始'),
                      selected: _scheduled == null,
                      onSelected: (_) => setState(() {
                        _history = null;
                        _scheduled = null;
                      }),
                    ),
                    TextButton(
                      onPressed: _pick,
                      child: Text(
                        _scheduled == null
                            ? '预约开始时间'
                            : '${careTime(_scheduled!.toIso8601String())} 开始',
                      ),
                    ),
                  ],
                ),
                const Text('持续时间'),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final h in [1, 2, 4])
                      ChoiceChip(
                        label: Text('$h 小时'),
                        selected: _hours == h,
                        onSelected: (_) => setState(() => _hours = h),
                      ),
                  ],
                ),
                if (temporary) ...[
                  TextButton(
                    onPressed: chooseDate,
                    child: Text(
                      _history == null
                          ? '指定可回看日期'
                          : '可回看自 ${careTime(_history!.toIso8601String())}',
                    ),
                  ),
                  if (_history != null)
                    TextButton(
                      onPressed: () => setState(() => _history = null),
                      child: const Text('仅从开始时可读'),
                    ),
                  const Text('默认仅从开始时可读。可选开始日及之前六天的本地零点，不能补记班前记录。'),
                ] else
                  CheckboxListTile(
                    value: _today,
                    onChanged: (v) => setState(() => _today = v ?? false),
                    title: const Text('允许回看开始当天零点以来的实记'),
                    subtitle: const Text('默认从交班开始可读。不能补记授权前的情况。'),
                  ),
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: person == null ? null : _prepare,
                  child: const Text('预览照护范围'),
                ),
              ] else ...[
                Text(
                  '${person!.nickname}（${roleTitle(person.role)}）${_access == 'record' ? '可查看和代记' : '仅可查看'}${child.childName}的${categoryTitle(_category)}记录。',
                  style: heading,
                ),
                const SizedBox(height: 16),
                Text('接收人 ID · ${person.yangyangId}'),
                const SizedBox(height: 8),
                Text(
                  '可读 · ${historyLabel(preview.historyMs, preview.startsAt)} 至 ${careTime(preview.endsAt)}\n可操作 · ${careTime(preview.startsAt)} 至 ${careTime(preview.endsAt)}',
                ),
                const SizedBox(height: 16),
                const Text(
                  '需本人接受，且只能在以上时间内使用。其他孩子和其他类别的资料不会开放。',
                  style: TextStyle(height: 1.6),
                ),
                if (_access == 'record')
                  const Text('代记时会注明实际登录的记录人。', style: TextStyle(height: 1.6)),
                const SizedBox(height: 26),
                FilledButton(
                  onPressed: () => Navigator.pop(context, preview),
                  child: const Text('发送照护邀请'),
                ),
                TextButton(
                  onPressed: () => setState(() => _preview = null),
                  child: const Text('调整范围'),
                ),
              ],
              const SizedBox(height: 14),
              const Text(
                '接受后可按授权使用实记。停止照护不改变家庭成员和原记录署名。',
                style: TextStyle(color: Color(0xFF526754), height: 1.5),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String historyLabel(int ms, String start) => careTime(
  ms == 0 ? start : DateTime.fromMillisecondsSinceEpoch(ms).toIso8601String(),
);

import 'package:material_ui/material_ui.dart';

class StageItem {
  const StageItem(this.id, this.topic, this.label, this.work);
  final String id, topic, label;
  final bool work;
}

List<StageItem> timeline(List<StageItem> items, Map<String, String> days) =>
    items.where((i) => days.containsKey(i.id)).toList()..sort((a, b) {
      final order = days[a.id]!.compareTo(days[b.id]!);
      return order == 0 ? a.id.compareTo(b.id) : order;
    });
List<StageItem> recommend(List<StageItem> items, Set<String> blocked) =>
    items.where((i) => !blocked.contains(i.topic)).toList();
String workCopy(List<StageItem> items, Map<String, String> days) => timeline(
  items.where((i) => i.work).toList(),
  days,
).map((i) => '${days[i.id]} · ${i.topic} · ${i.label}').join('\n');

class GrowthRecap extends StatelessWidget {
  const GrowthRecap(
    this.items,
    this.days,
    this.blocked,
    this.save,
    this.share,
    this.close, {
    super.key,
  });
  final List<StageItem> items;
  final Map<String, String> days;
  final Set<String> blocked;
  final void Function(Map<String, String>, Set<String>) save;
  final ValueChanged<String>? share;
  final VoidCallback close;
  @override
  Widget build(BuildContext context) {
    final selected = timeline(items, days);
    final copy = workCopy(items, days);
    final options = items.where((i) => !days.containsKey(i.id)).toList();
    final suggestions = recommend(options, blocked);
    Widget pick(StageItem i) => ListTile(
      title: Text(i.label),
      subtitle: Text(i.topic),
      trailing: Text(days[i.id] ?? '选择阶段日期'),
      onTap: () async {
        final date = await showDatePicker(
          context: context,
          initialDate: DateTime.tryParse(days[i.id] ?? '') ?? DateTime.now(),
          firstDate: DateTime(1900),
          lastDate: DateTime.now(),
        );
        if (date != null && context.mounted) {
          save({
            ...days,
            i.id: date.toIso8601String().substring(0, 10),
          }, blocked);
        }
      },
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextButton(onPressed: close, child: const Text('返回兴趣档案')),
        const Text('我的时间线', style: TextStyle(fontSize: 22)),
        const Text('日期由你指定，表示回顾阶段。原作、录音和目标没有原始日期。目标仅本人在原设备联网查看。'),
        if (selected.isEmpty) const Text('从下方选一项，标记它属于哪一天。'),
        for (final i in selected) ...[
          pick(i),
          TextButton(
            onPressed: () => save({...days}..remove(i.id), blocked),
            child: const Text('移出时间线'),
          ),
        ],
        if (copy.isNotEmpty) ...[
          const Text('只分享作品的阶段日期、类型和标题。目标仅自己可见。'),
          if (copy.length > 500)
            const Text('作品文字超过 500 字，请减少作品。')
          else if (share != null)
            FilledButton(
              onPressed: () => share!(copy),
              child: const Text('预览作品分享'),
            )
          else
            const Text('暂无可分享的家人'),
        ],
        const Divider(),
        const Text('话题推荐'),
        Wrap(
          children: [
            for (final topic in {...items.map((i) => i.topic), ...blocked})
              ActionChip(
                label: Text('${blocked.contains(topic) ? "恢复" : "屏蔽"}$topic'),
                onPressed: () => save(
                  days,
                  blocked.contains(topic)
                      ? ({...blocked}..remove(topic))
                      : {...blocked, topic},
                ),
              ),
          ],
        ),
        if (suggestions.isEmpty) const Text('暂无推荐，可在兴趣档案添加原作或录音，或去记录个人目标。'),
        for (final i in suggestions) pick(i),
        if (options.any((i) => blocked.contains(i.topic)))
          ExpansionTile(
            title: const Text('手动选择已屏蔽话题的原件'),
            children: [
              for (final i in options.where((i) => blocked.contains(i.topic)))
                pick(i),
            ],
          ),
      ],
    );
  }
}

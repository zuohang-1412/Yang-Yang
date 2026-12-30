part of 'shopping.dart';

class _MenuPanel extends StatefulWidget {
  const _MenuPanel(this.owner, this.verify);
  final String owner;
  final Future<bool> Function() verify;
  @override
  State<_MenuPanel> createState() => _MenuPanelState();
}

class _MenuPanelState extends State<_MenuPanel> {
  static const labels = [
    '菜名',
    '用餐场景',
    '食谱出处',
    '人数',
    '每人食材，每行如 豆腐 0.2 千克',
    '准备步骤',
    '烹饪步骤',
  ];
  final fields = List.generate(7, (_) => TextEditingController());
  final amounts = <String, TextEditingController>{};
  final ids = <String, String>{};
  late DateTime monday;
  String day = '周一', time = '午餐', error = '';
  String get slot => day + time;
  bool busy = false;
  MenuWeek? menu;
  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    monday = DateTime.utc(now.year, now.month, now.day - now.weekday + 1);
    update(load: true);
  }

  @override
  void dispose() {
    for (final field in [...fields, ...amounts.values]) {
      field.dispose();
    }
    super.dispose();
  }

  void fill([String? from]) {
    final meal = menu?.meals[from ?? slot];
    var index = 0;
    for (final key in [
      'title',
      'scene',
      'source',
      'people',
      'lines',
      '准备',
      '烹饪',
    ]) {
      fields[index++].text =
          meal?[key]?.toString() ?? (key == 'people' ? '1' : '');
    }
  }

  Future<void> update({
    void Function(MenuWeek)? change,
    bool load = false,
    void Function()? success,
  }) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = '';
    });
    try {
      final result = await weeklyMenu(
        widget.owner,
        monday.millisecondsSinceEpoch,
        widget.verify,
        change,
      );
      if (!mounted) return;
      menu = result;
      if (load) fill();
      success?.call();
    } on FormatException {
      error = '请填全菜谱，人数 1–99，数量为正数，克或毫升等最多三位小数。已购不能超过待购。';
    } catch (_) {
      error = '保存或读取失败，请核对账号并重试。';
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  void move(int days) {
    monday = monday.add(Duration(days: days));
    menu = null;
    for (final c in amounts.values) {
      c.clear();
    }
    ids.clear();
    fill();
    update(load: true);
  }

  Widget purchase(String key) {
    final c = amounts.putIfAbsent(key, () => TextEditingController());
    final w = menu!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('$key · 已购 ${w.bought(key)} · 待购 ${w.remaining(key)}'),
        if (w.remaining(key) != '0')
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: c,
                  decoration: InputDecoration(labelText: '本次已购 $key'),
                  onChanged: (_) => ids.remove(key),
                ),
              ),
              TextButton(
                onPressed: () {
                  final quantity = c.text.trim();
                  final id = ids.putIfAbsent(key, () => const Uuid().v4());
                  update(
                    change: (m) => m.buy(key, quantity, id),
                    success: () {
                      if (ids[key] == id) {
                        c.clear();
                        ids.remove(key);
                      }
                    },
                  );
                },
                key: ValueKey('记已购 $key'),
                child: const Text('记已购'),
              ),
            ],
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final w = menu;
    return AbsorbPointer(
      absorbing: busy,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('仅本机本人 · 每餐一份菜谱，拆分后保存即更新本周清单，不会下单。切换餐次前请保存。修改后本餐任务重新确认。'),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              TextButton(onPressed: () => move(-7), child: const Text('上周')),
              Text('${monday.year}/${monday.month}/${monday.day} 起'),
              TextButton(onPressed: () => move(7), child: const Text('下周')),
            ],
          ),
          if (busy) const LinearProgressIndicator(),
          if (error.isNotEmpty) Text(error),
          if (w == null && !busy)
            TextButton(
              onPressed: () => update(load: true),
              child: const Text('重新读取'),
            ),
          if (w != null) ...[
            Wrap(
              children: [
                for (final d in '一二三四五六日'.split(''))
                  ChoiceChip(
                    label: Text('周$d'),
                    selected: day == '周$d',
                    onSelected: (_) => setState(() {
                      day = '周$d';
                      fill();
                    }),
                  ),
              ],
            ),
            Wrap(
              children: [
                for (final t in ['早餐', '午餐', '晚餐'])
                  ChoiceChip(
                    label: Text(t),
                    selected: time == t,
                    onSelected: (_) => setState(() {
                      time = t;
                      fill();
                    }),
                  ),
              ],
            ),
            for (final key in w.meals.keys.where((k) => k != slot))
              TextButton(
                onPressed: () => setState(() => fill(key)),
                child: Text('复用$key 菜谱到$slot'),
              ),
            for (int i = 0; i < fields.length; i++)
              TextField(
                controller: fields[i],
                maxLines: i == 4 ? 5 : 1,
                decoration: InputDecoration(labelText: labels[i]),
              ),
            FilledButton(
              onPressed: () {
                final target = slot;
                final f = fields.map((c) => c.text.trim()).toList();
                update(
                  change: (m) => m.plan(
                    target,
                    f[0],
                    f[1],
                    f[2],
                    int.tryParse(f[3]) ?? 0,
                    f[4],
                    f[5],
                    f[6],
                  ),
                );
              },
              child: Text('保存$slot'),
            ),
            if (w.meals.isNotEmpty)
              OutlinedButton(
                onPressed: () => update(change: (m) => m.split()),
                child: const Text('拆分采购、准备和烹饪'),
              ),
            if (w.ready)
              for (final key in {
                ...w.needs.keys,
                for (final r in w.receipts.values) r['key'] as String,
              })
                purchase(key),
            for (final entry in w.meals.entries) ...[
              const Divider(),
              Text(
                '${entry.key} · ${entry.value["title"]} · ${entry.value["scene"]} · ${entry.value["people"]} 人\n出处：${entry.value["source"]}',
              ),
              for (final p in portions(
                entry.value['lines'],
                entry.value['people'],
              ).entries)
                Text('${p.key} × ${p.value / 1000}'),
              if (w.ready)
                for (final step in ['准备', '烹饪'])
                  CheckboxListTile(
                    title: Text('${entry.key}$step'),
                    subtitle: Text(entry.value[step]),
                    value: w.done(entry.key, step),
                    onChanged: (v) => update(
                      change: (m) => m.finish(
                        entry.key,
                        step,
                        v!,
                        entry.value['revision'],
                      ),
                    ),
                  ),
            ],
          ],
        ],
      ),
    );
  }
}

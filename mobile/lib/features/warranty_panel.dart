part of 'inventory.dart';

class _UnitPanel extends StatefulWidget {
  const _UnitPanel(this.batch, this.unit, this.places, this.save, {super.key});
  final Map<String, dynamic> batch;
  final Map<String, dynamic>? unit;
  final Iterable<String> places;
  final ValueChanged<UnitEdit>? save;
  @override
  State<_UnitPanel> createState() => _UnitPanelState();
}

class _UnitPanelState extends State<_UnitPanel> {
  final id = const Uuid().v4();
  final values = <String, String>{};
  String? confirm, error;
  @override
  Widget build(BuildContext context) {
    final u = widget.unit, b = widget.batch;
    final home = u?['state'] == '在家', loan = u?['state'] == '借出';
    Widget input(String key, String label) {
      values.putIfAbsent(
        key,
        () => u?[key]?.toString() ?? (key == 'lead' ? '0' : ''),
      );
      return TextFormField(
        key: ValueKey('unit-$key'),
        initialValue: values[key],
        decoration: InputDecoration(labelText: label),
        onChanged: (v) => values[key] = v.trim(),
      );
    }

    Widget button(String action, List<String> keys) {
      final danger = ['转赠', '解除建档'].contains(action);
      return TextButton(
        onPressed: widget.save == null
            ? null
            : () {
                final fields = {
                  for (final k in keys)
                    if (values.containsKey(k)) k: values[k]!,
                };
                for (final k in keys) {
                  final v = fields[k] ?? '';
                  if (v.isEmpty &&
                      [
                        'manual',
                        'proof',
                        'warranty',
                        'care',
                        'opening',
                      ].contains(k)) {
                    continue;
                  }
                  if (v.isEmpty ||
                      v.length > 256 ||
                      (['date', 'care', 'warranty', 'opened'].contains(k) &&
                          (!RegExp(r'^\d{4}-\d\d-\d\d$').hasMatch(v) ||
                              DateTime.tryParse(v)
                                      ?.toIso8601String()
                                      .substring(0, 10) !=
                                  v ||
                              v.compareTo(b['bought']) < 0 ||
                              (action == '归还' || k == 'opened') &&
                                  v.compareTo(
                                        DateTime.now()
                                            .toIso8601String()
                                            .substring(0, 10),
                                      ) >
                                      0)) ||
                      k == 'lead' &&
                          !(int.tryParse(v)?.clamp(0, 365) == int.tryParse(v) &&
                              int.tryParse(v) != null) ||
                      k == 'life' &&
                          ((int.tryParse(v) ?? 0) < 1 ||
                              (int.tryParse(v) ?? 0) > 3650)) {
                    setState(() => error = '请核对必填项与日期，实际归还和开封不能晚于今天');
                    return;
                  }
                }
                if (danger && confirm != action) {
                  setState(() => confirm = action);
                  return;
                }
                widget.save!(
                  UnitEdit(
                    u?['id'] ?? id,
                    b['id'],
                    u?['revision'] ?? 0,
                    action,
                    fields,
                  ),
                );
              },
        child: Text(confirm == action ? '确认$action' : action),
      );
    }

    const profile = ['name', 'manual', 'proof', 'warranty', 'care', 'lead'];
    return ExpansionTile(
      title: Text(u == null ? '单件建档' : "${u['name']} · ${u['state']}"),
      children: [
        const Text('仅本人本机记录。建档后保留原位置和数量，批量出库、移动和盘亏跳过建档件。日期用 YYYY-MM-DD。'),
        if (u != null) ...[
          Text("原位置 ${u['place']} · ${u['loan'] ?? ''}"),
          Text("说明书 ${u['manual']} · 保修凭证 ${u['proof']}"),
          Text("保修至 ${u['warranty']} · 保养 ${u['care']} · 提前 ${u['lead']} 天"),
          Text(u['history']),
        ],
        if (u == null) ...[
          for (final p in widget.places)
            ChoiceChip(
              label: Text('位置 $p'),
              selected: values['place'] == p,
              onSelected: (_) => setState(() => values['place'] = p),
            ),
          ChoiceChip(
            label: const Text('未开封'),
            selected: !values.containsKey('opening'),
            onSelected: (_) => setState(() => values.remove('opening')),
          ),
          for (final (i, o) in (b['openings'] as List).indexed)
            if (!b['boundOpenings'].contains(o['id']))
              ChoiceChip(
                label: Text(
                  "第${i + 1}件 · ${o['date']} 开封至 ${effectiveExpiry(o)}",
                ),
                selected: values['opening'] == o['id'],
                onSelected: (_) => setState(() => values['opening'] = o['id']),
              ),
        ],
        if (u == null || home || loan) ...[
          input('name', '单件名称或编号'),
          input('manual', '说明书链接或存放处（选填）'),
          input('proof', '保修凭证编号或存放处（选填）'),
          input('warranty', '保修到期日（留空取消）'),
          input('care', '保养日（留空取消）'),
          input('lead', '提前天数 0–365 · 当地 9 时提醒'),
          button(u == null ? '建档' : '保存', [
            ...profile,
            if (u == null) ...['place', 'opening'],
          ]),
          if (u != null) ...[
            if (home) input('who', '借给谁或转赠给谁'),
            input('date', loan ? '实际归还日' : '应还日'),
            if (home) button('借出', ['who', 'date']) else button('归还', ['date']),
            input('note', '维修记录'),
            button('维修', ['note']),
            if (home) ...[
              input('to', '新位置'),
              button('移动单件', ['to']),
              if (u['opening'] == null) ...[
                input('opened', '实际开封日'),
                input('life', '有效天数 1–3650'),
                button('开封', ['opened', 'life']),
              ] else
                button('撤销开封', []),
              const Text('转赠扣减此件，解除建档让此件回到批量管理。两者都会停止单件提醒并保留历史，不向他人发送资料。'),
              button('转赠', ['who']),
              button('解除建档', []),
            ],
          ],
        ],
        if (error != null) Text(error!),
      ],
    );
  }
}

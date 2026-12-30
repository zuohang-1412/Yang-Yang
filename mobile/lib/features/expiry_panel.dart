part of 'inventory.dart';

class _ExpiryPanel extends StatefulWidget {
  const _ExpiryPanel(this.batch, this.save, {super.key});
  final Map<String, dynamic> batch;
  final ValueChanged<BatchChange>? save;
  @override
  State<_ExpiryPanel> createState() => _ExpiryPanelState();
}

class _ExpiryPanelState extends State<_ExpiryPanel> {
  String date = '', life = '', lead = '';
  @override
  Widget build(BuildContext context) {
    final b = widget.batch;
    void submit({String undo = '', bool open = false, int? advance}) {
      widget.save?.call((
        batch: b['id'] as String,
        revision: b['expiryRevision'] as int,
        remaining: b['remaining'] as int,
        date: open ? date : '',
        life: int.tryParse(life) ?? 0,
        lead: advance ?? b['lead'] as int,
        undo: undo,
      ));
    }

    final days = int.tryParse(lead);
    final duration = int.tryParse(life);
    final canOpen =
        duration != null &&
        duration > 0 &&
        duration <= 3650 &&
        validPurchase(b['bought'], date, DateTime.now()) &&
        date.compareTo(DateTime.now().toIso8601String().substring(0, 10)) <= 0;
    return ExpansionTile(
      title: Text("开封与保质期 · 未开封 ${b['remaining'] - b['opened']}"),
      subtitle: Text(b['lead'] < 0 ? '批次提醒已关闭' : "提前 ${b['lead']} 天及到期时发送本机提醒"),
      children: [
        const Text(
          '批量出库跳过建档件，先扣最早登记开封的散件。建档件请在单件档案内操作。开封当天算第 1 天，以包装和开封期限中较早者为准。',
        ),
        for (final entry in b['openings'])
          TextButton(
            onPressed:
                widget.save == null ||
                    (b['boundOpenings'] ?? []).contains(entry['id'])
                ? null
                : () => submit(undo: entry['id']),
            child: Text(
              "${entry['date']} 开封 · 开封期限至 ${effectiveExpiry(entry)} · 撤销开封",
            ),
          ),
        if (b['remaining'] > b['opened'] + (b['boundSealed'] ?? 0)) ...[
          TextField(
            key: const ValueKey('openDate'),
            decoration: const InputDecoration(labelText: '实际开封日 YYYY-MM-DD'),
            onChanged: (v) => setState(() => date = v.trim()),
          ),
          TextField(
            key: const ValueKey('life'),
            decoration: const InputDecoration(labelText: '开封后有效天数（1–3650）'),
            onChanged: (v) => setState(() => life = v),
          ),
          TextButton(
            onPressed: widget.save != null && canOpen
                ? () => submit(open: true)
                : null,
            child: const Text('登记开封一件'),
          ),
        ],
        TextField(
          key: const ValueKey('lead'),
          decoration: const InputDecoration(labelText: '提前几天提醒（0 仅到期，最多 365）'),
          onChanged: (v) => setState(() => lead = v),
        ),
        TextButton(
          onPressed:
              widget.save != null && days != null && days >= 0 && days <= 365
              ? () => submit(advance: days)
              : null,
          child: const Text('保存批次提醒'),
        ),
        if (b['lead'] >= 0)
          TextButton(
            onPressed: widget.save == null ? null : () => submit(advance: -1),
            child: const Text('关闭批次提醒'),
          ),
      ],
    );
  }
}

class _LimitsPanel extends StatefulWidget {
  const _LimitsPanel(this.row, this.save, {super.key});
  final Map<String, dynamic> row;
  final ValueChanged<StockLimits>? save;
  @override
  State<_LimitsPanel> createState() => _LimitsPanelState();
}

class _LimitsPanelState extends State<_LimitsPanel> {
  late int? days = widget.row['days'] ?? 0, sealed = widget.row['sealed'] ?? 0;
  @override
  Widget build(BuildContext context) => ExpansionTile(
    title: const Text('按剩余天数或未开封量补货'),
    children: [
      TextFormField(
        initialValue: '${widget.row['days'] ?? 0}',
        key: const ValueKey('days'),
        decoration: const InputDecoration(labelText: '预计剩余天数不超过（1–365，0 关闭）'),
        onChanged: (v) => setState(() => days = int.tryParse(v)),
      ),
      TextFormField(
        initialValue: '${widget.row['sealed'] ?? 0}',
        key: const ValueKey('sealed'),
        decoration: const InputDecoration(labelText: '未开封量低于（0 关闭）'),
        onChanged: (v) => setState(() => sealed = int.tryParse(v)),
      ),
      TextButton(
        onPressed:
            widget.save != null &&
                days != null &&
                days! >= 0 &&
                days! <= 365 &&
                sealed != null &&
                sealed! >= 0 &&
                sealed! <= 99999999
            ? () => widget.save!((
                item: widget.row['id'] as String,
                days: days!,
                sealed: sealed!,
              ))
            : null,
        child: const Text('保存补货条件'),
      ),
    ],
  );
}

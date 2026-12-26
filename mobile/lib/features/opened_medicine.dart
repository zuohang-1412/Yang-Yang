import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../api/client.g.dart';
import 'identity/data/identity_repository.dart';
import 'medicine.dart' show balance, verifiedDay;

bool validOpening(String start, String end, String today) =>
    [start, end].every((s) => s.isEmpty || verifiedDay(s).isNotEmpty) &&
    start.compareTo(today) <= 0 &&
    (end.isEmpty || start.compareTo(end) <= 0);

String _day(DateTime date) => date.toIso8601String().split('T').first;

String nextReview(String last) {
  final d = DateTime.parse(last);
  final end = DateTime.utc(d.year, d.month + 2, 0);
  return _day(DateTime.utc(end.year, end.month, d.day.clamp(1, end.day)));
}

bool matchesMedicine(
  String name,
  String lot,
  Map<String, String> row,
  String query,
) => [
  name,
  lot,
  row['英文名'],
  row['别名'],
].any((s) => s?.toLowerCase().contains(query.trim().toLowerCase()) ?? false);

class OpenedMedicine extends ConsumerStatefulWidget {
  const OpenedMedicine({
    required this.scope,
    required this.board,
    required this.exit,
    super.key,
  });
  final CabinetKey scope;
  final CabinetBoard board;
  final VoidCallback exit;
  @override
  ConsumerState<OpenedMedicine> createState() => _OpenedMedicineState();
}

class _OpenedMedicineState extends ConsumerState<OpenedMedicine> {
  final revision = IdentityRepository.sessionRevision.value;
  static const labels = [
    '开封日',
    '开封后截止日',
    '英文名',
    '别名',
    '说明书来源',
    '批准信息来源',
    '地区',
    '资料日期',
  ];
  Map<String, Map<String, String>>? book;
  String? selected;
  String query = '', error = '';
  bool busy = false;
  final fields = {for (final label in labels) label: TextEditingController()};
  String get today => _day(DateTime.now());

  @override
  void initState() {
    super.initState();
    refresh();
  }

  @override
  void dispose() {
    for (final c in fields.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> refresh({Map<String, String>? save}) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = '';
    });
    try {
      final next = await ref
          .read(identityProvider)
          .openedMedicine(
            widget.scope,
            widget.board.version,
            revision,
            () => mounted,
            request: save == null ? null : selected,
            expected: book?[selected],
            replacement: save,
          );
      if (!mounted) return;
      book = next;
      if (!next.containsKey(selected)) selected = null;
    } catch (_) {
      book = null;
      selected = null;
      error = '核对未完成，请返回入库并联网重查权限与保存结果';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void save() {
    final data = {for (final e in fields.entries) e.key: e.value.text.trim()};
    if (!validOpening(data['开封日']!, data['开封后截止日']!, today) ||
        !validOpening(data['资料日期']!, '', today)) {
      setState(() => error = '请核对日期格式与先后，开封日和资料日期不能在未来');
      return;
    }
    refresh(save: data);
  }

  String review(Map<String, String> row) {
    final last = row['复查日'];
    if (last == null) return '尚未复查';
    final due = nextReview(last);
    return '上次复查 $last · 下次复查 $due${today.compareTo(due) >= 0 ? " · 到期待复查" : ""}';
  }

  @override
  Widget build(BuildContext context) {
    final rows = book;
    final items = widget.board.items.where(
      (b) => rows?.containsKey(b.request) ?? false,
    );
    final current = items.where((b) => b.request == selected).firstOrNull;
    final row = rows?[selected] ?? const <String, String>{};
    final matches = items.where(
      (b) => matchesMedicine(b.name, b.lot, rows![b.request]!, query),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text('本地索引 · 仅本人本机。来源是手填线索，原文与更新请回原机构核对。日期不代表用药建议。'),
        if (error.isNotEmpty) Text(error),
        if (busy) const Text('核对中'),
        if (current == null) ...[
          TextButton(
            onPressed: busy ? null : widget.exit,
            child: const Text('返回入库'),
          ),
          if (rows != null) ...[
            TextFormField(
              key: const ValueKey('medicine-search'),
              initialValue: query,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(labelText: '中文名、英文名、别名或批号'),
              onChanged: (s) => setState(() => query = s),
            ),
            Text('找到 ${matches.length} 批'),
            for (final b in matches) ...[
              const Divider(),
              Text('${b.name} · ${b.specification} · ${b.location}'),
              Text(review(rows[b.request]!)),
              OutlinedButton(
                onPressed: () {
                  for (final e in fields.entries) {
                    e.value.text = rows[b.request]![e.key] ?? '';
                  }
                  setState(() {
                    selected = b.request;
                    error = '';
                  });
                },
                child: Text('核对批号 ${b.lot}'),
              ),
            ],
          ],
        ] else ...[
          TextButton(
            onPressed: busy
                ? null
                : () => setState(() {
                    selected = null;
                    error = '';
                  }),
            child: const Text('返回检索'),
          ),
          Text(
            '${current.name} · ${current.specification} · 批号 ${current.lot} · ${current.location} · ${balance(current.thousandths)}${current.unit}',
          ),
          Text('盒装有效期至 ${current.expiry.isEmpty ? "待核对" : current.expiry}'),
          for (final label in labels)
            Text('$label ${(row[label] ?? "").isEmpty ? "待核对" : row[label]}'),
          Text(review(row)),
          TextButton(
            onPressed: busy
                ? null
                : () => refresh(save: {...row, '复查日': today}),
            child: const Text('已回原机构复查，按月再核对'),
          ),
          const Divider(),
          const Text('编辑本机信息 · 日期填 YYYY-MM-DD，不确定请留空。保存修改后需重新复查。'),
          for (final label in labels)
            TextField(
              key: ValueKey(label),
              controller: fields[label],
              enabled: !busy,
              autocorrect: false,
              enableSuggestions: false,
              maxLength: 120,
              decoration: InputDecoration(labelText: label, counterText: ''),
            ),
          FilledButton(
            onPressed: busy ? null : save,
            child: const Text('确认保存核对信息'),
          ),
        ],
      ],
    );
  }
}

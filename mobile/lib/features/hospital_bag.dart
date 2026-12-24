import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import 'diary_store.dart';
import 'identity/data/identity_repository.dart';

class HospitalBag extends StatefulWidget {
  const HospitalBag(
    this.owner,
    this.repo,
    this.verify,
    this.reload, {
    super.key,
  });
  final String owner;
  final IdentityRepository repo;
  final Future<bool> Function() verify;
  final Future<void> Function() reload;
  @override
  State<HospitalBag> createState() => _HospitalBagState();
}

class _HospitalBagState extends State<HospitalBag> {
  final name = TextEditingController(),
      count = TextEditingController(),
      unit = TextEditingController();
  List<BagLine> lines = [];
  final overlaps = <BagLine, int?>{};
  bool busy = false;
  BagLine? editing;
  (BagLine, String, int?)? review;
  final session = IdentityRepository.sessionRevision.value;
  final scope = IdentityRepository.receiptScope.value;
  bool get active =>
      mounted &&
      session == IdentityRepository.sessionRevision.value &&
      scope == IdentityRepository.receiptScope.value;
  Future<bool> current() async => active && await widget.verify() && active;
  String message = '';
  @override
  void dispose() {
    name.dispose();
    count.dispose();
    unit.dispose();
    super.dispose();
  }

  Future<void> update({
    BagNeed? add,
    BagLine? toggle,
    int? prepared,
    BagLine? remove,
    BagLine? buy,
    bool confirm = false,
  }) async {
    if (busy || !active) return;
    if (editing != null && (buy != null || toggle != null || remove != null)) {
      return;
    }
    final previous = review;
    review = null;
    setState(() {
      busy = true;
      message = '';
    });
    try {
      final shared = <String>[];
      String? reviewed;
      if (buy != null) {
        Future<String> check() async {
          final board = await widget.repo.authenticated(
            (api, t) => api.todoBoard(t),
          );
          final completed = <String>[];
          shared.clear();
          for (final e in board.items) {
            if (!bagMatches(buy.need.name, e.title)) continue;
            if (e.senderMs == 0 && e.recipientMs == 0) {
              shared.add(e.title);
            } else {
              completed.add(
                jsonEncode([e.requestId, e.title, e.senderMs, e.recipientMs]),
              );
            }
          }
          return jsonEncode(completed..sort());
        }

        final done = await check();
        if (!mounted || !await widget.verify() || !mounted) return;
        if (shared.isNotEmpty) {
          message = '指派中已有同名待办，请先核对';
          return;
        }
        final snapshot = (buy, done, overlaps[buy]);
        if (confirm && previous != snapshot) throw StateError('changed');
        if (done != '[]' || buy.purchases != '[]') {
          if (!confirm) {
            review = snapshot;
            return;
          }
          reviewed = buy.purchases;
        }
      }
      if (!mounted) return;
      lines = await hospitalBag(
        widget.owner,
        current,
        add: add,
        revise: add == null ? null : editing,
        toggle: toggle,
        prepared: prepared,
        remove: remove,
        buy: buy,
        overlap: overlaps[buy],
        shared: shared,
        reviewed: reviewed,
      );
      if (!mounted) return;
      overlaps.clear();
      if (editing != null && add == null && !lines.contains(editing)) {
        cancelEdit();
        message = '库存或待办已变化，请重新核对数量';
      }
      if (add != null) {
        editing = null;
        name.clear();
        count.clear();
        unit.clear();
      }
      if (buy != null) {
        message = '已加入本人待办。可在该单上逐人预览并确认邀请。';
        await widget.reload();
      }
    } catch (_) {
      message = add != null ? '请检查重名、物品名、正整数数量和中文单位' : '未能核对，请联网刷新库存和待办后再试';
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  void cancelEdit() {
    editing = null;
    name.clear();
    unit.clear();
    count.clear();
    message = '';
    review = null;
  }

  Widget line(BagLine row) {
    final blocked = busy || editing != null;
    final n = row.need, gap = bagGap(row, overlaps[row]);
    return Column(
      children: [
        CheckboxListTile(
          value: row.packed == n.count,
          onChanged: blocked ? null : (_) => update(toggle: row),
          title: Text('${n.name} · 需要 ${n.count} ${n.unit}'),
          subtitle: Text(
            row.packed == n.count
                ? '已备好'
                : row.mixed
                ? '单位不一致，请手动核对'
                : '库存 ${row.stock} ${n.unit} · ${gap == null
                      ? "请核对重叠数量"
                      : gap <= 0
                      ? "已足够"
                      : "还缺 $gap ${n.unit}"}',
          ),
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            IconButton(
              onPressed: blocked || row.packed == 0
                  ? null
                  : () => update(toggle: row, prepared: row.packed - 1),
              icon: const Icon(Icons.remove),
              tooltip: '少备一件',
            ),
            Text('已备 ${row.packed} ${n.unit}'),
            IconButton(
              onPressed: blocked || row.packed == n.count
                  ? null
                  : () => update(toggle: row, prepared: row.packed + 1),
              icon: const Icon(Icons.add),
              tooltip: '多备一件',
            ),
          ],
        ),
        if (!row.mixed &&
            row.stock > 0 &&
            row.packed > 0 &&
            row.packed < n.count)
          TextFormField(
            key: ValueKey((row, lines)),
            keyboardType: TextInputType.number,
            enabled: !busy,
            maxLength: 8,
            decoration: InputDecoration(
              labelText: '库存中已装包的${n.name}数量',
              helperText:
                  '不重叠填 0，最多 ${row.stock < row.packed ? row.stock : row.packed} ${n.unit}',
            ),
            onChanged: (value) => setState(() {
              review = null;
              overlaps[row] = int.tryParse(value);
            }),
          ),
        if (row.pending)
          const Text('同名待办已存在，请先核对')
        else if (review?.$1 == row) ...[
          Text('同名记录已购或已完成，不代表已入库。请核对库存与已备量。若已计入或属于历史记录，确认仍需补 $gap ${n.unit}。'),
          TextButton(
            onPressed: busy
                ? null
                : () => setState(() {
                    review = null;
                  }),
            child: const Text('返回核对'),
          ),
          FilledButton(
            onPressed: blocked ? null : () => update(buy: row, confirm: true),
            child: const Text('已核对，仍需补购'),
          ),
        ] else if (!row.mixed && gap != null && gap > 0)
          TextButton(
            onPressed: blocked ? null : () => update(buy: row),
            child: Text('加入本人待办 · ${n.name} × $gap ${n.unit}'),
          ),
        if (!row.pending)
          TextButton(
            onPressed: busy || editing != null
                ? null
                : () => setState(() {
                    review = null;
                    editing = row;
                    name.text = n.name;
                    unit.text = n.unit;
                    count.text = n.count.toString();
                    message = '请在上方修改数量，不能少于已备量';
                  }),
            child: Text('调整${n.name}数量'),
          ),
        TextButton(
          onPressed: busy || editing != null ? null : () => update(remove: row),
          child: const Text('移出清单（保留待办）'),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => ExpansionTile(
    title: const Text('待产包清单'),
    onExpansionChanged: (open) {
      if (open) {
        update();
      } else {
        review = null;
      }
    },
    children: [
      const Text(
        '仅本人本机可见。按实际需要填写，勾选表示已备好。按同名同单位合计各处库存，已备与库存相加，减去重复部分。请核对可用量，已购不等于入库。',
      ),
      TextField(
        key: const ValueKey('bagname'),
        controller: name,
        enableSuggestions: false,
        autocorrect: false,
        enableIMEPersonalizedLearning: false,
        enabled: !busy && editing == null,
        maxLength: 24,
        decoration: const InputDecoration(labelText: '物品名（中文或字母）'),
      ),
      Row(
        children: [
          Expanded(
            child: TextField(
              key: const ValueKey('bagcount'),
              controller: count,
              enabled: !busy,
              maxLength: 8,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: '需要数量'),
            ),
          ),
          Expanded(
            child: TextField(
              key: const ValueKey('bagunit'),
              controller: unit,
              enabled: !busy && editing == null,
              maxLength: 4,
              decoration: const InputDecoration(labelText: '中文单位'),
            ),
          ),
        ],
      ),
      TextButton(
        onPressed: busy
            ? null
            : () => update(
                add: (
                  name: name.text.trim(),
                  count: int.tryParse(count.text.trim()) ?? 0,
                  unit: unit.text.trim(),
                ),
              ),
        child: Text(editing == null ? '添加到本人清单' : '保存需要数量'),
      ),
      if (editing != null)
        TextButton(
          onPressed: busy
              ? null
              : () => setState(() {
                  cancelEdit();
                }),
          child: const Text('取消调整'),
        ),
      TextButton(
        onPressed: busy ? null : () => update(),
        child: const Text('刷新清单与库存'),
      ),
      if (message.isNotEmpty) Text(message),
      ...lines.map(line),
    ],
  );
}

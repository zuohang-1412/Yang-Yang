import 'inventory_batch.dart';

import 'package:uuid/uuid.dart';

import 'diary_store.dart';

import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'identity/data/identity_repository.dart';
import 'offline_record.dart';

bool matchesItem(Map<String, dynamic> item, String query) {
  final key = query.trim().toLowerCase();
  return [
    'name',
    'location',
  ].any((k) => (item[k] as String).toLowerCase().contains(key));
}

int? itemQuantity(String text) =>
    RegExp(r'^[1-9][0-9]{0,7}$').hasMatch(text.trim())
    ? int.parse(text.trim())
    : null;

class Inventory extends StatefulWidget {
  const Inventory({super.key, required this.owner, required this.repo});
  final String owner;
  final IdentityRepository repo;
  @override
  State<Inventory> createState() => _InventoryState();
}

class _InventoryState extends State<Inventory> {
  final details = List.generate(4, (_) => TextEditingController());
  String? selected;
  bool first = false;
  final fields = List.generate(5, (_) => TextEditingController());
  final revision = IdentityRepository.sessionRevision.value;
  bool busy = false, hidden = true, ready = false;
  String? error;
  Uint8List? draft;
  String operation = const Uuid().v4();
  List<Map<String, dynamic>> items = [];
  bool get current =>
      mounted && revision == IdentityRepository.sessionRevision.value;
  @override
  void initState() {
    super.initState();
    IdentityRepository.sessionRevision.addListener(invalidate);
  }

  void invalidate() {
    if (mounted) {
      setState(() {
        items = [];
        draft = null;
        hidden = true;
      });
    }
  }

  @override
  void dispose() {
    IdentityRepository.sessionRevision.removeListener(invalidate);
    for (final f in [...fields, ...details]) {
      f.dispose();
    }
    super.dispose();
  }

  Future<void> refresh({
    StockUse? use,
    StockBatch? batch,
    bool? mask,
    Map<String, dynamic>? add,
  }) async {
    if (busy || !current) return;
    setState(() {
      busy = true;
      error = null;
      if (mask == true) hidden = true;
    });
    try {
      final data = await localInventory(
        widget.owner,
        () async =>
            current &&
            await widget.repo.diaryOwner() == widget.owner &&
            current,
        use: use,
        batch: batch,
        mask: mask,
        add: add,
      );
      if (!current) return;
      if (batch != null) {
        selected = null;
        first = false;
        for (final f in details) {
          f.clear();
        }
      }
      if (use != null) pending = null;
      if (add != null || batch != null) operation = const Uuid().v4();
      if (add != null) {
        for (final f in fields) {
          f.clear();
        }
        draft = null;
      }
      setState(() {
        items = data.items;
        hidden = data.hidden;
        ready = true;
      });
    } catch (_) {
      if (current) {
        setState(() {
          hidden = true;
          ready = false;
          error = '未能核对本机物品，请重试';
        });
      }
    } finally {
      if (current) setState(() => busy = false);
    }
  }

  Future<void> pick() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final bytes = await const MethodChannel('yangyang/reminders')
          .invokeMethod<Uint8List>('journalPhoto');
      if (!current || bytes == null) return;
      final image = await decodePhoto(bytes, preview: true);
      try {
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        if (current && png != null) {
          draft = png.buffer.asUint8List();
        }
      } finally {
        image.dispose();
      }
    } catch (_) {
      if (current) error = '请选择不超过 4 MB 的有效照片';
    } finally {
      if (current) setState(() => busy = false);
    }
  }

  void save() {
    final values = fields.map((f) => f.text.trim()).toList();
    final count = itemQuantity(values[2]);
    if (count == null || [0, 1, 3].any((i) => values[i].isEmpty)) {
      setState(() => error = '请填写名称、位置、单位和最多八位的正整数数量');
      return;
    }
    if (first && readBatch(operation, count) == null) return;
    refresh(
      batch: first ? readBatch(operation, count) : null,
      add: {
        'id': operation,
        'name': values[0],
        'location': values[1],
        'quantity': count,
        'unit': values[3],
        'photo': draft,
      },
    );
  }

  StockBatch? readBatch(String item, int? count) {
    final d = details.map((f) => f.text.trim()).toList();
    final price = unitCents(d[1]);
    if (count == null ||
        price == null ||
        !validPurchase(d[0], d[2], DateTime.now())) {
      setState(() => error = '数量须为正整数，单价为非负金额（最多八位整数、两位小数），购入日不能晚于今天或到期日');
      return null;
    }
    return (
      id: operation,
      item: item,
      quantity: count,
      bought: d[0],
      cents: price,
      expires: d[2],
    );
  }

  List<Widget> inputs(bool extra) => [
    const Text('仅登记库存，不产生交易'),
    for (final i in [if (extra) 3, 0, 1, 2])
      TextField(
        key: ValueKey('batch$i'),
        enabled: !busy,
        controller: details[i],
        decoration: InputDecoration(
          labelText: ['购入日期 YYYY-MM-DD', '单价（元）', '到期日 YYYY-MM-DD', '本批数量'][i],
        ),
      ),
  ];

  StockUse? pending;

  Widget consume(
    Map<String, dynamic> row,
    String? batch,
    int left,
    String label, [
    int? cents,
  ]) {
    final active =
        pending != null &&
        pending!.item == row['id'] &&
        pending!.batch == batch;
    if (active) {
      final action = pending!.discard ? '丢弃' : '领用';
      final cost = pending!.discard ? ' · ${stockLoss(cents, 1)}' : '';
      return Column(
        children: [
          Text(
            "确认从${row['location']}的${row['name']}（$label）$action 1 ${row['unit']}？$cost · 不新增支出",
          ),
          FilledButton(
            onPressed: busy ? null : () => refresh(use: pending),
            child: Text('确认$action'),
          ),
          TextButton(
            onPressed: busy ? null : () => setState(() => pending = null),
            child: Text('取消$action'),
          ),
        ],
      );
    }
    return Wrap(
      children: [
        for (final discard in [false, true])
          TextButton(
            onPressed:
                busy ||
                    left == 0 ||
                    pending != null ||
                    selected != null ||
                    first
                ? null
                : () => setState(() {
                    pending = (
                      discard: discard,
                      id: const Uuid().v4(),
                      item: row['id'] as String,
                      batch: batch,
                      quantity: 1,
                    );
                  }),
            child: Text("${discard ? '丢弃' : '领用'} 1 ${row['unit']} · $label"),
          ),
      ],
    );
  }

  List<Widget> history(Map<String, dynamic> row) {
    final batches = row['batches'] as List<Map<String, dynamic>>;
    final unit = row['unit'];
    final uses = row['uses'] as List<Map<String, dynamic>>;
    final labels = {
      for (final (i, b) in batches.indexed)
        b['id']: "第${i + 1}批 · ${b['bought']}",
    };

    final prices = {for (final b in batches) b['id']: b['cents'] as int};
    final left =
        row['quantity'] -
        batches.fold<int>(0, (sum, b) => sum + (b['remaining'] as int));
    return [
      if (left > 0 || uses.any((u) => u['batch'] == null)) ...[
        Text('未分批 $left $unit'),
        consume(row, null, left, '未分批'),
      ],

      for (final b in batches) ...[
        ListTile(
          title: Text("${b['bought']} 购入 ${b['quantity']} $unit"),
          subtitle: Text(
            "单价 ¥${(b['cents'] / 100).toStringAsFixed(2)} · ${b['expires']} 到期",
          ),
        ),
        Text("${labels[b['id']]} · 剩余 ${b['remaining']} $unit"),
        consume(row, b['id'], b['remaining'], labels[b['id']]!, b['cents']),
      ],
      for (final u in uses)
        Text(
          "${labels[u['batch']] ?? '未分批'} · 已${u['discarded'] == 1 ? '丢弃' : '领用'} ${u['quantity']} $unit${u['discarded'] == 1 ? ' · ${stockLoss(prices[u['batch']], u['quantity'])}' : ''} · ${DateTime.fromMillisecondsSinceEpoch(u['used_ms']).toString().substring(0, 16)}",
        ),
      if (selected == row['id']) ...[
        ...inputs(true),
        if (error != null) Text(error!),
        FilledButton(
          onPressed: busy
              ? null
              : () {
                  final batch = readBatch(
                    row['id'],
                    itemQuantity(details[3].text),
                  );
                  if (batch == null) return;
                  if (batch.quantity + row['quantity'] > 99999999) {
                    setState(() => error = '合计不能超过 99999999');
                    return;
                  }
                  refresh(batch: batch);
                },
          child: const Text('确认入库'),
        ),
        TextButton(
          onPressed: busy
              ? null
              : () => setState(() {
                  selected = null;
                  error = null;
                  for (final f in details) {
                    f.clear();
                  }
                }),
          child: const Text('取消入库'),
        ),
      ] else
        TextButton(
          onPressed: busy || pending != null || first || selected != null
              ? null
              : () => setState(() {
                  selected = row['id'];
                  error = null;
                }),
          child: const Text('分批入库'),
        ),
    ];
  }

  Widget thumbnail(Uint8List photo) => Image.memory(
    photo,
    errorBuilder: (_, _, _) => const Icon(Icons.broken_image),
    width: 56,
    height: 56,
    fit: BoxFit.cover,
    semanticLabel: '私人物品缩略图',
  );
  @override
  Widget build(BuildContext context) {
    if (!current) return const SizedBox.shrink();
    final results = items
        .where((r) => matchesItem(r, fields.last.text))
        .toList();
    return ExpansionTile(
      title: const Text('按位置找物品'),
      subtitle: const Text('本机保存 · 仅自己可见'),
      onExpansionChanged: (open) {
        if (open && !ready) refresh();
      },
      children: [
        if (busy) const LinearProgressIndicator(),
        if (error != null) Text(error!),
        if (!ready && !busy)
          TextButton(onPressed: refresh, child: const Text('重新读取物品')),
        if (ready) ...[
          SwitchListTile(
            title: const Text('遮挡私人物品缩略图'),
            value: hidden,
            onChanged: busy ? null : (v) => refresh(mask: v),
          ),
          for (int i = 0; i < 4; i++)
            TextField(
              key: ValueKey('item$i'),
              controller: fields[i],
              enabled: !busy,
              maxLength: [48, 96, 8, 12][i],
              keyboardType: i == 2 ? TextInputType.number : TextInputType.text,
              decoration: InputDecoration(
                labelText: ['物品名称', '存放位置', '数量', '单位（如包）'][i],
              ),
            ),
          CheckboxListTile(
            title: const Text('同时登记首批购入信息'),
            value: first,
            onChanged: busy || pending != null || selected != null
                ? null
                : (v) => setState(() {
                    first = v!;
                    for (final f in details) {
                      f.clear();
                    }
                  }),
          ),
          if (first) ...inputs(false),
          if (draft != null && !hidden) thumbnail(draft!),
          TextButton(
            onPressed: busy ? null : pick,
            child: Text(draft == null ? '添加物品照片' : '更换物品照片'),
          ),
          FilledButton(
            onPressed: busy || pending != null || selected != null
                ? null
                : save,
            child: const Text('登记物品'),
          ),
          TextField(
            key: const ValueKey('item4'),
            controller: fields.last,
            enabled: selected == null && pending == null,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(labelText: '搜索名称或位置'),
          ),
          if (pending != null)
            TextButton(
              onPressed: busy ? null : () => setState(() => pending = null),
              child: const Text('放弃待确认的领用并恢复搜索'),
            ),
          if (results.isEmpty) Text(items.isEmpty ? '还没有物品' : '没有匹配的物品'),
          for (final row in results)
            ExpansionTile(
              key: ValueKey(row['id']),
              title: Text(row['name']),
              subtitle: Text(row['location']),
              leading: hidden || row['photo'] == null
                  ? null
                  : thumbnail(row['photo']),
              children: [
                Text("${row['quantity']} ${row['unit']}"),
                ...history(row),
                if (!hidden && row['photo'] != null) thumbnail(row['photo']),
              ],
            ),
        ],
      ],
    );
  }
}

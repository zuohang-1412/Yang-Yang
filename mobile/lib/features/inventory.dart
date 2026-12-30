import 'expiry.dart';

import 'dart:convert';

import 'package:lpinyin/lpinyin.dart';

import 'intake_panel.dart';
import 'shopping.dart';
import '../api/client.g.dart';
import 'inventory_batch.dart';

import 'package:uuid/uuid.dart';

import 'diary_store.dart';

import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'identity/data/identity_repository.dart';
import 'offline_record.dart';

part 'locations_panel.dart';
part 'wardrobe_panel.dart';
part 'expiry_panel.dart';
part 'warranty_panel.dart';

bool matchesItem(Map<String, dynamic> item, String query) {
  final key = query.trim().toLowerCase();
  if (key.isEmpty) return true;
  return [
    item['name'],
    item['location'],
    ...?item['places']?.keys,
    ...?item['labels']?.values,
  ].whereType<String>().any(
    (v) =>
        v.toLowerCase().contains(key) ||
        PinyinHelper.getShortPinyin(v).toLowerCase().contains(key),
  );
}

int? itemQuantity(String text) =>
    RegExp(r'^[1-9][0-9]{0,7}$').hasMatch(text.trim())
    ? int.parse(text.trim())
    : null;

String? restockLine(Map<String, dynamic> row, TodoBoard? board) =>
    _suggestion(row, board)?.text;

({String text, bool available})? _suggestion(
  Map<String, dynamic> row,
  TodoBoard? board,
) {
  final floor = row.containsKey('minimum') ? row['minimum'] : 0;
  if (!row.containsKey('minimum') &&
      row['days'] == null &&
      row['sealed'] == null) {
    return null;
  }
  final label = "${row['name']} · ${row['location']}";
  final check = (text: '$label · 库存数值缺失或不一致，请本人核对', available: false);
  final quantity = row['quantity'];
  if (floor is! int || floor < 0 || quantity is! int || quantity < 0) {
    return check;
  }
  final advice = stockAdvice(row, DateTime.now());
  if (advice.count == 0) return null;
  final unit = row['unit'];
  final batches = row['batches'];
  if (batches is! List || unit is! String || unit.isEmpty) return check;
  var loose = quantity;
  final sources = <String>[];
  for (final (i, b) in batches.indexed) {
    final n = b['remaining'];
    if (n is! int || n < 0 || n > loose) return check;
    loose -= n;
    sources.add("第${i + 1}批 · ${b['bought']} · 剩 $n $unit");
  }
  if (loose > 0 || batches.isEmpty) sources.add('未分批 $loose $unit');
  final id = row['proposal'];
  final order = board?.items
      .where((a) => !a.incoming && a.todo == id)
      .firstOrNull;
  final job = row['job'];
  final status = order == null && job != null
      ? job['deleted_ms'] != 0
            ? '原采购单已删除'
            : job['mine'] != 0 || job['peer'] != 0
            ? '已有采购单 · 已购'
            : job['assignment_state'].toString().startsWith('restock:')
            ? '已有采购待办 · 负责人 · 我'
            : '已有采购待办 · 请刷新指派核对原单'
      : board == null || id == null
      ? '采购单暂无法核实，请联网刷新指派'
      : order == null
      ? (board.deleted.any((a) => a.todo == id) ? '原采购单已删除' : '未查到关联采购单')
      : order.senderMs != 0 || order.recipientMs != 0
      ? '已有采购单 · 已购'
      : order.accepted
      ? '已有采购单 · 已接受待买'
      : '已有采购单 · 待接受';
  return (
    available:
        board != null &&
        id != null &&
        order == null &&
        job == null &&
        !board.deleted.any((a) => a.todo == id),
    text:
        '$label · 余量 $quantity $unit · 下限 $floor $unit · ${advice.basis}\n${sources.join("\n")}\n$status',
  );
}

class Inventory extends StatefulWidget {
  const Inventory({
    super.key,
    required this.owner,
    required this.repo,
    this.board,
    this.receiptEpoch = 0,
    this.invite,
    this.reload,
  });
  final VoidCallback? reload;
  final int receiptEpoch;
  final TodoBoard? board;
  final void Function(SendTodo)? invite;
  final String owner;
  final IdentityRepository repo;
  @override
  State<Inventory> createState() => _InventoryState();
}

class _InventoryState extends State<Inventory> {
  String? focused;
  final target = GlobalKey();
  int focusRevision = 0;
  void locate(Map<String, dynamic> row, Map<String, dynamic> b) {
    setState(() {
      focusRevision++;
      focused = b['id'];
      selectedPhoto = row['id'];
      fields.last.clear();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (current && target.currentContext != null) {
        Scrollable.ensureVisible(target.currentContext!, alignment: .35);
      }
    });
  }

  final details = List.generate(4, (_) => TextEditingController());
  String? selected, selectedPhoto;
  bool first = false, returning = false;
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

  @override
  void didUpdateWidget(Inventory oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.receiptEpoch != widget.receiptEpoch && ready) refresh();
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

  Future<void> plan(Map<String, dynamic> row) async {
    final gap = stockAdvice(row, DateTime.now()).count;
    if (gap == 0) {
      await refresh();
      return;
    }
    var quantity = '$gap';
    var preview = false;
    final count = await showDialog<int>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) {
          final n = itemQuantity(quantity);
          return AlertDialog(
            title: Text(preview ? '核对本人采购待办' : '选择补货数量'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(restockLine(row, widget.board)!),
                  if (!preview)
                    TextFormField(
                      initialValue: quantity,
                      key: const ValueKey('restockCount'),
                      keyboardType: TextInputType.number,
                      decoration: InputDecoration(
                        labelText: '采购数量',
                        errorText: n == null ? '请输入正整数，最多八位' : null,
                      ),
                      onChanged: (v) => update(() => quantity = v),
                    )
                  else
                    Text(
                      "采购 · ${row['name']} × $n ${row['unit']}\n负责人 · 我。仅存本机，不发送邀请。",
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('取消'),
              ),
              if (preview)
                TextButton(
                  onPressed: () => update(() => preview = false),
                  child: const Text('修改数量'),
                ),
              FilledButton(
                onPressed: n == null
                    ? null
                    : () => preview
                          ? Navigator.pop(ctx, n)
                          : update(() => preview = true),
                child: Text(preview ? '确认生成本人待办' : '预览待办'),
              ),
            ],
          );
        },
      ),
    );
    if (count == null || !current || widget.board == null) return;
    await refresh(
      planDraft: (
        proposal: row['proposal'] as String,
        quantity: row['quantity'] as int,
        floor: row['minimum'] as int,
        count: count,
        batches: restockBatches(row['batches']),
      ),
    );
  }

  Future<void> refresh({
    UnitEdit? unitEdit,
    StockLimits? limits,
    BatchChange? change,
    RestockDraft? planDraft,
    DurableCost? cost,
    String? renew,
    ({String item, int floor})? reminder,
    StockUse? use,
    StockBatch? batch,
    bool? mask,
    Map<String, dynamic>? add,
  }) async {
    if (busy || !current) return;
    setState(() {
      busy = true;
      error = null;
      if (mask == true) {
        hidden = true;
        items = [];
        fields.last.clear();
      }
    });
    try {
      if (change != null && change.lead >= 0 ||
          unitEdit != null &&
              ['保存', '建档'].contains(unitEdit.action) &&
              [
                'care',
                'warranty',
              ].any((k) => unitEdit.fields[k]?.isNotEmpty == true)) {
        try {
          if (await clipChannel.invokeMethod<bool>('authorized') != true &&
              current) {
            await clipChannel.invokeMethod<bool>('request');
          }
        } on PlatformException {
          stockIssues.add(widget.owner);
        } on MissingPluginException {
          stockIssues.add(widget.owner);
        }
      }
      if (!current) return;
      if (planDraft != null) {
        final latest = await widget.repo.authenticated(
          (api, t) => api.todoBoard(t),
        );
        if (!current ||
            latest.items.any(
              (r) => !r.incoming && r.todo == planDraft.proposal,
            ) ||
            latest.deleted.any((d) => d.todo == planDraft.proposal)) {
          throw StateError('changed');
        }
      }
      final data = await localInventory(
        widget.owner,
        () async =>
            current &&
            await widget.repo.diaryOwner() == widget.owner &&
            current,
        unitEdit: unitEdit,
        limits: limits,
        change: change,
        draft: planDraft,
        cost: cost,
        renew: renew,
        reminder: reminder,
        use: use,
        returning: returning,
        batch: batch,
        mask: mask,
        add: add,
      );
      if (!current) return;
      if (planDraft != null) widget.reload?.call();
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
          error = planDraft == null ? '未能核对本机物品，请重试' : '库存或原单待核对，请刷新指派并重新读取物品';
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
      final action = returning
          ? '退货'
          : pending!.discard
          ? '丢弃'
          : '领用';
      final cost = pending!.discard ? ' · ${stockLoss(cents, 1)}' : '';
      return Column(
        children: [
          Text(
            "确认从${row['location']}的${row['name']}（$label）$action 1 ${row['unit']}？$cost · 不新增支出，退款须另记",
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
        for (final kind in [0, 1, if (batch != null) 2])
          TextButton(
            onPressed:
                busy ||
                    left == 0 ||
                    pending != null ||
                    selected != null ||
                    first
                ? null
                : () => setState(() {
                    returning = kind == 2;
                    pending = (
                      discard: kind == 1,
                      id: const Uuid().v4(),
                      item: row['id'] as String,
                      batch: batch,
                      quantity: 1,
                    );
                  }),
            child: Text(
              "${kind == 2
                  ? '退货'
                  : kind == 1
                  ? '丢弃'
                  : '领用'} 1 ${row['unit']} · $label",
            ),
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
    Widget calculator(
      String source,
      String label,
      Map<String, dynamic>? batch,
    ) {
      final saved = row['costs'][source];
      return _CostPanel(
        key: ValueKey((row['id'], source, saved?['revision'])),
        label: label,
        purchase: batchPurchase(batch),
        basis: purchaseBasis(batch),
        saved: saved,
        save: busy
            ? null
            : (repair, resale, times) => refresh(
                cost: (
                  item: row['id'],
                  source: source,
                  revision: saved?['revision'] ?? 0,
                  repair: repair,
                  resale: resale,
                  times: times,
                ),
              ),
      );
    }

    return [
      if (left > 0 || uses.any((u) => u['batch'] == null)) ...[
        Text('未分批 $left $unit'),
        consume(row, null, left, '未分批'),
        calculator('', '未分批', null),
      ],

      for (final b in batches) ...[
        if (focused == b['id']) Text('已定位到此批次', key: target),
        if (b['original'] != null) Text("收货原单 ${b['original']}"),
        ListTile(
          title: Text("${b['bought']} 购入 ${b['quantity']} $unit"),
          subtitle: Text(
            "单价 ¥${(b['cents'] / 100).toStringAsFixed(2)} · ${b['expires']} 到期",
          ),
        ),
        Text("${labels[b['id']]} · 剩余 ${b['remaining']} $unit"),
        if (b['units'] != null)
          for (final u in [
            ...b['units'],
            if (b['remaining'] > b['reserved']) null,
          ])
            _UnitPanel(
              b,
              u,
              (row['places'] as Map).keys.cast<String>(),
              busy ? null : (edit) => refresh(unitEdit: edit),
              key: ValueKey((
                widget.owner,
                b['id'],
                u?['id'],
                u?['revision'],
                b['remaining'],
                b['reserved'],
              )),
            ),
        if (batches.length > 1)
          Text(
            "本批 · ${stockAdvice({
              'quantity': b['remaining'],
              'batches': [b],
              'uses': uses.where((u) => u['batch'] == b['id']),
            }, DateTime.now()).basis}",
          ),
        for (final duration in b['durations']) Text(duration),
        if (b['remaining'] > 0)
          _ExpiryPanel(
            b,
            busy ? null : (v) => refresh(change: v),
            key: ValueKey((b['id'], b['expiryRevision'], b['remaining'])),
          ),
        consume(
          row,
          b['id'],
          b['remaining'] - b['reserved'],
          labels[b['id']]!,
          b['cents'],
        ),
        calculator(b['id'], labels[b['id']]!, b),
      ],
      for (final u in uses)
        Text(
          "${labels[u['batch']] ?? '未分批'} · 已${u['returned'] == 1
              ? '退货'
              : u['id'].toString().startsWith('count:')
              ? '盘亏'
              : u['discarded'] == 1
              ? '丢弃'
              : '领用'} ${u['quantity']} $unit${u['discarded'] == 1 ? ' · ${stockLoss(prices[u['batch']], u['quantity'])}' : ''} · ${DateTime.fromMillisecondsSinceEpoch(u['used_ms']).toString().substring(0, 16)}",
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
    final suggestions = [
      for (final r in items)
        if (_suggestion(r, widget.board) case final result?) (r, result),
    ];
    final results = items
        .where((r) => matchesItem(r, fields.last.text))
        .toList();
    return ExpansionTile(
      key: ValueKey(focusRevision),
      initiallyExpanded: focused != null,
      title: const Text('按位置找物品'),
      subtitle: const Text('本机保存 · 仅自己可见'),
      onExpansionChanged: (open) {
        if (open) refresh();
      },
      children: [
        if (busy) const LinearProgressIndicator(),
        if (error != null) Text(error!),
        if (!ready && !busy)
          TextButton(onPressed: refresh, child: const Text('重新读取物品')),
        if (ready) ...[
          if (stockIssues.contains(widget.owner))
            TextButton(
              onPressed: busy ? null : () => refresh(),
              child: const Text('系统提醒未确认，请检查通知权限后重试'),
            ),
          for (final r in items)
            for (final (index, b) in (r['batches'] as List).indexed)
              if (expiryNotice(b, DateTime.now()) case final message?)
                TextButton(
                  onPressed: busy || pending != null
                      ? null
                      : () => locate(r, b),
                  child: Text(
                    "${r['name']} · 第${index + 1}批 · ${b['bought']} 购入 · 剩 ${b['remaining']} ${r['unit']} · $message",
                  ),
                ),
          if (!hidden)
            _Wardrobe(
              widget.owner,
              () async =>
                  current &&
                  await widget.repo.diaryOwner() == widget.owner &&
                  current,
              key: ValueKey(('closet', widget.owner, items)),
            ),
          IntakePanel(
            widget.owner,
            () async =>
                current &&
                await widget.repo.diaryOwner() == widget.owner &&
                current,
            refresh,
            key: ValueKey(widget.owner),
          ),
          ExpansionTile(
            title: const Text('汇总补货建议'),
            subtitle: const Text('仅本人设置补货条件的物品 · 采购单以上次指派同步为准'),
            children: [
              if (!busy) ...[
                TextButton(
                  onPressed: () async {
                    final saved = await Navigator.of(context).push<bool>(
                      MaterialPageRoute(
                        builder: (_) => Shopping(widget.repo, widget.owner),
                      ),
                    );
                    if (saved == true && current) widget.reload?.call();
                  },
                  child: const Text('整理成人清单'),
                ),
                if (suggestions.isEmpty) const Text('暂无不足或待核对的物品'),
                for (final (row, result) in suggestions)
                  ListTile(
                    title: Text(result.text),
                    subtitle: result.available
                        ? TextButton(
                            onPressed: widget.invite == null
                                ? null
                                : () => plan(row),
                            child: Text("选择补货 · ${row['location']}"),
                          )
                        : null,
                  ),
                TextButton(onPressed: refresh, child: const Text('重新核对库存')),
              ],
            ],
          ),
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
            onChanged: (_) => setState(() {
              selectedPhoto = null;
            }),
            decoration: const InputDecoration(labelText: '搜索名称或位置'),
          ),
          if (!hidden)
            for (final row in results)
              for (final pin in row['markers'])
                _Marker(
                  row,
                  pin,
                  () => setState(() {
                    fields.last.text = row['name'];
                    selectedPhoto = row['id'];
                  }),
                ),
          if (pending != null)
            TextButton(
              onPressed: busy ? null : () => setState(() => pending = null),
              child: const Text('放弃待确认的领用并恢复搜索'),
            ),
          if (results.isEmpty) Text(items.isEmpty ? '还没有物品' : '没有匹配的物品'),
          for (final row in results)
            ExpansionTile(
              key: ValueKey((row['id'], selectedPhoto == row['id'])),
              initiallyExpanded: selectedPhoto == row['id'],
              title: Text(row['name']),
              subtitle: Text(row['location']),
              leading: hidden || row['photo'] == null
                  ? null
                  : thumbnail(row['photo']),
              children: [
                Text("${row['quantity']} ${row['unit']}"),
                if (!hidden)
                  _LocationPanel(
                    key: ValueKey((
                      row['id'],
                      row['revision'],
                      row['quantity'],
                    )),
                    row: row,
                    save: busy
                        ? null
                        : (from, to, n, labels, photo, x, y, id) async {
                            setState(() => busy = true);
                            try {
                              await placeStock(
                                widget.owner,
                                () async =>
                                    current &&
                                    await widget.repo.diaryOwner() ==
                                        widget.owner &&
                                    current,
                                item: row['id'],
                                request: id,
                                revision: row['revision'],
                                from: from,
                                to: to,
                                quantity: n,
                                labels: labels,
                                photo: photo,
                                x: x,
                                y: y,
                              );
                            } finally {
                              if (current) setState(() => busy = false);
                            }
                            await refresh();
                          },
                  ),
                ...history(row),
                Text(stockAdvice(row, DateTime.now()).basis),
                _LimitsPanel(
                  row,
                  busy ? null : (v) => refresh(limits: v),
                  key: ValueKey((row['id'], row['days'], row['sealed'])),
                ),
                StockRule(
                  key: ValueKey((
                    row['id'],
                    row['days'],
                    row['sealed'],
                    stockAdvice(row, DateTime.now()).count,
                    row['minimum'],
                    row['quantity'],
                    row['proposal'],
                  )),
                  row: row,
                  board: widget.board,
                  invite: busy ? null : widget.invite,
                  renew: busy ? null : () => refresh(renew: row["proposal"]),
                  save: busy
                      ? null
                      : (n) => refresh(
                          reminder: (item: row['id'] as String, floor: n),
                        ),
                ),
                if (!hidden && row['photo'] != null) thumbnail(row['photo']),
              ],
            ),
        ],
      ],
    );
  }
}

class StockRule extends StatefulWidget {
  const StockRule({
    super.key,
    required this.row,
    required this.board,
    required this.invite,
    required this.renew,
    required this.save,
  });
  final Map<String, dynamic> row;
  final TodoBoard? board;
  final void Function(SendTodo)? invite;
  final VoidCallback? renew;
  final ValueChanged<int>? save;
  @override
  State<StockRule> createState() => _StockRuleState();
}

class _StockRuleState extends State<StockRule> {
  String minimum = '', amount = '';
  String? selected;
  @override
  Widget build(BuildContext context) {
    final r = widget.row;
    final floor = r['minimum'] as int? ?? 0;
    final gap = stockAdvice(r, DateTime.now()).count;
    final count = amount.isEmpty ? gap : itemQuantity(amount);
    final people = widget.board?.people ?? <Candidate>[];
    final existing = widget.board?.items
        .where((a) => !a.incoming && a.todo == r['proposal'])
        .firstOrNull;
    final job = r['job'];
    final closed =
        job != null && job['assignment_state'].toString().startsWith('restock:')
        ? job['mine'] != 0
        : existing != null
        ? (existing.senderMs != 0 || existing.recipientMs != 0)
        : widget.board?.deleted.any((d) => d.todo == r['proposal']) == true;
    final target = people.where((p) => p.ref == selected).firstOrNull;
    final title = "采购 · ${r['name']} × $count ${r['unit']}";
    return Column(
      children: [
        TextField(
          key: const ValueKey('floor'),
          keyboardType: TextInputType.number,
          decoration: InputDecoration(
            labelText: floor == 0 ? '本机余量下限' : '本机余量下限 · $floor',
          ),
          onChanged: (v) => setState(() => minimum = v),
        ),
        TextButton(
          onPressed: widget.save == null || itemQuantity(minimum) == null
              ? null
              : () => widget.save!(itemQuantity(minimum)!),
          child: const Text('保存下限'),
        ),
        if (floor > 0)
          TextButton(
            onPressed: widget.save == null ? null : () => widget.save!(0),
            child: const Text('关闭提醒（保留采购单）'),
          ),
        if (gap > 0 && closed)
          TextButton(
            onPressed: widget.renew,
            child: const Text('上次采购已购或已删除，另建补货建议'),
          )
        else if (gap > 0 && (existing != null || job != null))
          const Text('已加入采购单，请在待办查看')
        else if (gap > 0) ...[
          Text("本机补货建议 · 核对上方批次，建议补 $gap ${r['unit']}"),
          TextField(
            key: const ValueKey('planned'),
            keyboardType: TextInputType.number,
            decoration: InputDecoration(labelText: '采购数量（留空采纳 $gap）'),
            onChanged: (v) => setState(() {
              amount = v;
              selected = null;
            }),
          ),
          if (people.isEmpty) const Text('请开启本次指派同步，核对可邀请的家人'),
          if (count != null) ...[
            for (final p in people)
              TextButton(
                onPressed: () => setState(() => selected = p.ref),
                child: Text('选择 ${p.name}'),
              ),
            if (target != null) ...[
              Text('$title\n仅向 ${target.name} 发送此标题和数量，不共享库存、位置和照片。接受后可共同勾选。'),
              FilledButton(
                onPressed: widget.invite == null
                    ? null
                    : () => widget.invite!(
                        SendTodo(
                          todo: r['proposal'],
                          title: title,
                          recipient: target.ref,
                          planned: count,
                        ),
                      ),
                child: const Text('确认邀请采购'),
              ),
            ],
          ] else
            const Text('请输入 1 至 99999999 的整数'),
        ],
      ],
    );
  }
}

class _CostPanel extends StatefulWidget {
  const _CostPanel({
    super.key,
    required this.label,
    required this.purchase,
    required this.basis,
    required this.saved,
    required this.save,
  });
  final String label;
  final String basis;
  final int? purchase;
  final Map<String, dynamic>? saved;
  final void Function(int, int, int)? save;
  @override
  State<_CostPanel> createState() => _CostPanelState();
}

class _CostPanelState extends State<_CostPanel> {
  late final fields = [
    for (final name in ['repair', 'resale', 'times'])
      TextEditingController(
        text: name == 'times'
            ? "${widget.saved?[name] ?? 0}"
            : moneyCents(widget.saved?[name] ?? 0).substring(1),
      ),
  ];
  @override
  void dispose() {
    for (final f in fields) {
      f.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final repair = unitCents(fields[0].text),
        resale = unitCents(fields[1].text);
    final times = fields[2].text.trim() == '0'
        ? 0
        : itemQuantity(fields[2].text);
    final saved = widget.saved;
    return ExpansionTile(
      title: const Text('核算耐用品成本'),
      subtitle: Text(
        saved == null
            ? widget.label
            : '${widget.label} · 已保存\n${costSummary(widget.purchase, saved['repair'], saved['resale'], saved['times'])}',
      ),
      children: [
        Text(widget.basis),
        const Text('填写累计值，覆盖上次记录。转售仅用于核算，库存另行处理。使用次数不扣库存。仅本人本机可见，不记账。'),
        for (final i in [0, 1, 2])
          TextField(
            key: ValueKey('cost$i'),
            controller: fields[i],
            enabled: widget.save != null,
            keyboardType: TextInputType.numberWithOptions(decimal: i != 2),
            decoration: InputDecoration(
              labelText: ['累计维修（元）', '转售收回（元）', '累计使用次数'][i],
            ),
            onChanged: (_) => setState(() {}),
          ),
        if (repair == null || resale == null || times == null)
          const Text('请填非负数，整数最多八位，金额最多两位小数，次数为整数')
        else ...[
          Text('预览\n${costSummary(widget.purchase, repair, resale, times)}'),
          FilledButton(
            onPressed: widget.save == null
                ? null
                : () => widget.save!(repair, resale, times),
            child: const Text('保存累计值'),
          ),
        ],
      ],
    );
  }
}

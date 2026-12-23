import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../api/client.g.dart';
import '../api/transport.dart';
import 'diary_store.dart';
import 'identity/data/identity_repository.dart';
import 'inventory_batch.dart';

class ReceiptPanel extends StatefulWidget {
  const ReceiptPanel({
    super.key,
    required this.row,
    required this.owner,
    required this.repo,
    required this.verify,
    required this.refresh,
  });
  final AssignedTodo row;
  final String owner;
  final IdentityRepository repo;
  final Future<bool> Function() verify;
  final VoidCallback refresh;
  @override
  State<ReceiptPanel> createState() => _ReceiptPanelState();
}

class _ReceiptPanelState extends State<ReceiptPanel> {
  bool busy = false, split = false;
  String? error, side;
  ReceiptOptions? options;
  BillChoice? bill;
  List<Map<String, dynamic>> stock = [];
  Map<String, dynamic>? item, pending;
  final date = TextEditingController(
    text: DateTime.now().toIso8601String().substring(0, 10),
  );
  final expiry = TextEditingController();
  AssignedTodo get row => widget.row;
  int get count => side == 'sender' ? row.senderCount : row.recipientCount;
  bool foreground = true;
  int generation = 0;
  Timer? timer;
  late final AppLifecycleListener listener;
  @override
  void initState() {
    super.initState();
    listener = AppLifecycleListener(
      onStateChange: (state) {
        foreground = state == AppLifecycleState.resumed;
        if (!foreground && mounted) setState(clear);
      },
    );
  }

  void clear() {
    generation++;
    timer?.cancel();
    options = null;
    item = null;
    bill = null;
    stock = [];
    pending = null;
  }

  Future<bool> verify() async =>
      mounted && foreground && await widget.verify() && mounted && foreground;
  @override
  void dispose() {
    clear();
    listener.dispose();
    date.dispose();
    expiry.dispose();
    super.dispose();
  }

  Future<void> run(Future<void> Function() action) async {
    if (busy || !foreground) return;
    timer?.cancel();
    generation++;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      if (await verify()) await action();
    } catch (e) {
      if (!mounted) return;
      clear();
      error = '请重新核对权限、账单和网络。已提交的收货请在原设备继续。';
    } finally {
      if (mounted) {
        setState(() => busy = false);
        watch();
      }
    }
  }

  Future<ReceiptOptions> query() => widget.repo.authenticated(
    (api, t) => api.receiptOptions(
      AcceptTodo(requestId: row.requestId, revision: row.revision),
      t,
    ),
  );

  void watch() {
    final previous = options;
    if (previous == null) return;
    final epoch = generation;
    timer = Timer(const Duration(seconds: 8), () async {
      ReceiptOptions? latest;
      try {
        if (await verify()) latest = await query();
      } catch (_) {
        latest = null;
      }
      if (!mounted || epoch != generation) return;
      if (latest == null ||
          latest.status != previous.status ||
          latest.taken != previous.taken ||
          [...previous.choices, ...previous.linked].any(
            (old) => ![
              ...latest!.choices,
              ...latest.linked,
            ].any((c) => old.bill == c.bill && old.blocked == c.blocked),
          )) {
        setState(() {
          clear();
          error = '账单或权限可能已变化，请重新核对';
        });
      } else {
        watch();
      }
    });
  }

  Future<void> load() async {
    final epoch = generation;
    bill = null;
    side = null;
    item = null;
    options = null;
    pending = null;
    final result = await query();
    if (!await verify() || epoch != generation) return;
    final saved = await stockReceipt(widget.owner, verify, row.requestId);
    final data = await localInventory(widget.owner, verify);
    if (!await verify() || epoch != generation) return;
    pending = saved;
    options = result;
    stock = data.items;
    split = result.taken.isNotEmpty;
  }

  Future<void> submit() async {
    final id = row.requestId;
    final epoch = generation;
    if (pending == null) {
      if (!validPurchase(date.text, expiry.text, DateTime.now()) ||
          item!['quantity'] + count > 99999999) {
        error = '请核对购入日、到期日和库存上限';
        return;
      }
      final paid = side == 'sender' ? row.senderPaid : row.recipientPaid;
      if (paid > 0 && paid != bill!.cents + 1) {
        error = '原单金额与所选已购记录不一致，请核对';
        return;
      }
      final op = ReceivePurchase(
        requestId: id,
        revision: row.revision,
        senderMs: row.senderMs,
        recipientMs: row.recipientMs,
        bill: bill!.bill,
        intent: const Uuid().v4(),
        side: side!,
        split: split,
        applied: false,
      );
      pending = await stockReceipt(
        widget.owner,
        verify,
        id,
        prepare: {
          ...op.toJson(),
          'item': item!['id'],
          'reference': bill!.reference,
          'count': count,
          'cost': bill!.cents,
          'bought': date.text,
          'expires': expiry.text,
        },
      );
    }
    final op = ReceivePurchase.fromJson(pending!);
    if (!await verify()) return;
    try {
      await widget.repo.authenticated((api, t) => api.receivePurchase(op, t));
    } on ApiFailure catch (e) {
      if (['received', 'check_marks', 'check_receipt'].contains(e.code)) {
        await stockReceipt(widget.owner, verify, id, finish: op.intent);
        pending = null;
      }
      rethrow;
    }
    if (epoch != generation) return;
    await stockReceipt(widget.owner, verify, id, apply: op.intent);
    if (!await verify()) return;
    widget.refresh();
    final ack = ReceivePurchase.fromJson({...op.toJson(), 'applied': true});
    await widget.repo.authenticated((api, t) => api.receivePurchase(ack, t));
    await stockReceipt(widget.owner, verify, id, finish: op.intent);
    await load();
  }

  @override
  Widget build(BuildContext context) {
    final o = options;
    final both = row.senderMs > 0 && row.recipientMs > 0;
    return Column(
      children: [
        TextButton(
          onPressed: busy ? null : () => run(load),
          child: const Text('核对收货与原账单'),
        ),
        if (error != null) Text(error!),
        if (o != null) ...[
          Text(o.status),
          for (final b in o.linked)
            Text(
              '已关联 ${b.label} · ¥${(b.cents / 100).toStringAsFixed(2)} · 原单 ${b.reference}',
            ),
          if (pending != null)
            FilledButton(
              onPressed: busy ? null : () => run(submit),
              child: const Text('继续上次收货'),
            )
          else if (o.status != '采购完成' && !(o.taken.isNotEmpty && !both)) ...[
            if (both && o.taken.isEmpty)
              SwitchListTile(
                value: split,
                onChanged: busy
                    ? null
                    : (v) => setState(() {
                        split = v;
                        side = null;
                      }),
                title: const Text('确有两次购买，分别收货'),
              ),
            for (final (k, ms, n, paid) in [
              ('sender', row.senderMs, row.senderCount, row.senderPaid),
              (
                'recipient',
                row.recipientMs,
                row.recipientCount,
                row.recipientPaid,
              ),
            ])
              if (ms > 0 && !o.taken.contains(k))
                ChoiceChip(
                  label: Text(
                    "${both && !split ? '确认同一笔，' : ''}按${k == 'sender' ? '发起人' : '负责人'}记录收 $n 件${paid == 0 ? '' : ' · ¥${((paid - 1) / 100).toStringAsFixed(2)}'}",
                  ),
                  selected: side == k,
                  onSelected: busy
                      ? null
                      : (_) => setState(() {
                          side = k;
                          bill = null;
                        }),
                ),
            if (side != null) ...[
              const Text('选择已付原单。疑似重复请先到账本核对。'),
              if (o.choices.isEmpty) const Text('暂无可关联的原单'),
              for (final b in o.choices)
                ListTile(
                  title: Text(
                    "${b.label} · ¥${(b.cents / 100).toStringAsFixed(2)}",
                  ),
                  subtitle: Text("${b.reference}${b.blocked ? ' · 待核对' : ''}"),
                  selected: b == bill,
                  onTap: busy || b.blocked
                      ? null
                      : () => setState(() => bill = b),
                ),
            ],
            if (bill != null) ...[
              const Text('选择本机库存。位置和批次不共享。'),
              if (stock.isEmpty) const Text('请先在按位置找物品中登记库存'),
              for (final s in stock)
                ListTile(
                  title: Text(
                    "${s['name']} · ${s['location']} · ${s['quantity']} ${s['unit']}",
                  ),
                  selected: item == s,
                  onTap: busy ? null : () => setState(() => item = s),
                ),
              if (item != null) ...[
                TextField(
                  controller: date,
                  enabled: !busy,
                  decoration: const InputDecoration(
                    labelText: '购入日 YYYY-MM-DD',
                  ),
                ),
                TextField(
                  key: const ValueKey('receiptExpiry'),
                  controller: expiry,
                  enabled: !busy,
                  decoration: const InputDecoration(
                    labelText: '到期日 YYYY-MM-DD',
                  ),
                ),
                Text(
                  "入库后 ${item!['quantity'] + count} ${item!['unit']}。不再扣款，退货与退款分开登记。",
                ),
                FilledButton(
                  onPressed: busy ? null : () => run(submit),
                  child: const Text('确认关联并入库'),
                ),
              ],
            ],
          ],
        ],
      ],
    );
  }
}

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../api/client.g.dart';
import 'identity/data/identity_repository.dart';
import 'medicine.dart';

class MedicineLinkPanel extends StatefulWidget {
  const MedicineLinkPanel({
    super.key,
    required this.repo,
    required this.target,
    required this.label,
    required this.rows,
    required this.index,
    required this.description,
    required this.revision,
    required this.live,
    required this.onClose,
  });
  final IdentityRepository repo;
  final String target, label, description;
  final List<Map<String, dynamic>> rows;
  final int index, revision;
  final bool Function() live;
  final VoidCallback onClose;
  @override
  State<MedicineLinkPanel> createState() => _Panel();
}

class _Panel extends State<MedicineLinkPanel> {
  final amount = TextEditingController();
  late List<Map<String, dynamic>> rows = widget.rows;
  List<FamilyOverview> homes = [];
  LinkScope? scope;
  LinkBoard? board;
  MedicineBatch? selected;
  LinkChange? pending;
  String message = '';
  bool busy = false;
  Timer? expiry;
  bool get live => mounted && widget.live();
  bool get undone => rows[widget.index]['undone'] != null;

  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void dispose() {
    expiry?.cancel();
    amount.dispose();
    super.dispose();
  }

  Future<void> load({FamilyOverview? home, LinkChange? change}) async {
    if (!live || busy) return;
    expiry?.cancel();
    setState(() {
      busy = true;
      message = '';
      board = null;
      pending = null;
      selected = null;
      amount.clear();
    });
    try {
      rows = await widget.repo.medication(
        widget.target,
        widget.label,
        widget.revision,
        () => live,
        expected: rows,
        stockIndex: widget.index,
        stockOperation: (owner, record) =>
            widget.repo.authenticatedOwner(owner, (api, t) async {
              if (!live) throw StateError('closed');
              if (change != null) {
                if (change.actor != owner ||
                    change.record != record ||
                    undone && change.action != 'detach') {
                  throw StateError('changed');
                }
                board = await api.medicineLink(change, t);
              } else if (home == null) {
                final list = await api.myFamilies(t);
                homes = list.items
                    .where(
                      (h) =>
                          widget.target == 'self' ||
                          widget.target.startsWith('${h.familyId}/'),
                    )
                    .toList();
              } else {
                final key = CabinetKey(
                  family: home.familyId,
                  actor: owner,
                  roster: home.rosterVersion,
                );
                final cabinet = await api.checkCabinet(key, t);
                if (!live || !cabinet.enabled) throw StateError('disabled');
                scope = LinkScope(
                  family: key.family,
                  actor: owner,
                  roster: key.roster,
                  version: cabinet.version,
                  record: record,
                  target: widget.target,
                );
                board = await api.medicineLinks(scope!, t);
              }
            }),
      );
      if (!live) return;
      if (board != null) {
        expiry = Timer(const Duration(seconds: 60), () {
          if (live) {
            setState(() {
              board = null;
              selected = null;
              pending = null;
              amount.clear();
              message = '请重新选择家庭核权';
            });
          }
        });
      }
    } catch (_) {
      board = null;
      homes = [];
      message = '结果待核对。请联网后重新进入，核对本家药箱授权及流水，勿重复出库。';
    } finally {
      if (live) setState(() => busy = false);
    }
  }

  void prepare(String action, MedicineBatch b, [StockReceipt? receipt]) {
    final s = scope!;
    final n = receipt?.amount ?? medicineAmount(amount.text.trim(), b.unit);
    setState(() {
      if (n <= 0 || receipt == null && n > b.thousandths) {
        message = '请核对库存单位和可用余量';
        return;
      }
      message = '';
      pending = LinkChange(
        family: s.family,
        actor: s.actor,
        roster: s.roster,
        version: s.version,
        record: s.record,
        target: s.target,
        revision: board!.events.length,
        action: action,
        request: receipt?.request ?? const Uuid().v4(),
        batch: b.request,
        unit: b.unit,
        amount: n,
        before: receipt?.before ?? b.thousandths,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final data = board, b = selected, p = pending;
    final last = data?.events.lastOrNull;
    final active = last != null && last.action != 'detach';
    Widget button(String title, VoidCallback fn) =>
        OutlinedButton(onPressed: busy ? null : fn, child: Text(title));
    MedicineBatch batch(String id) =>
        data!.items.singleWhere((i) => i.request == id);
    String summary(StockReceipt r) {
      final item = batch(r.batch);
      return '${item.name} · ${item.specification} · 批号 ${item.lot} · ${item.location} · 出库 ${balance(r.amount)}${item.unit}（${balance(r.before)} → ${balance(r.before - r.amount)}${item.unit}）';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(widget.description),
        if (undone) const Text('用药已撤销，仅可核对和解除原关联'),
        const Text('不确定批次可暂不关联。已登记出库请选已有流水。仅向服务提交记录编号、核权对象和库存选择，不上传本条药名和时间。'),
        if (message.isNotEmpty) Text(message),
        if (busy)
          const Text('正在核对…')
        else if (data == null) ...[
          if (homes.isEmpty && message.isEmpty) const Text('暂无可用家庭'),
          for (final h in homes)
            button(
              '本人药箱 · ${h.name} · ${h.familyId.substring(0, 8)}',
              () => load(home: h),
            ),
        ] else ...[
          Text(
            '本人药箱 · ${homes.singleWhere((h) => h.familyId == scope!.family).name} · ${scope!.family.substring(0, 8)}',
          ),
          for (final e in data.events)
            Text(
              '${e.action == "detach"
                  ? "已解除"
                  : e.action == "new"
                  ? "已出库并关联"
                  : "关联已有流水"} · ${summary(data.receipts.singleWhere((r) => r.request == e.request))}',
            ),
          if (p != null) ...[
            batchRow(batch(p.batch)),
            Text(
              '库存数量 ${balance(p.amount)}${p.unit} · ${balance(p.before)} → ${balance(p.before - p.amount)}${p.unit}',
            ),
            if (p.action != 'new') const Text('仅变更关联，原出库流水和余量不变'),
            button(switch (p.action) {
              'new' => '确认关联并出库',
              'reuse' => '确认关联已有流水',
              _ => '确认解除关联',
            }, () => load(change: p)),
            button('取消操作', () => setState(() => pending = null)),
          ] else if (active) ...[
            const Text('当前已关联，解除不会退回库存'),
            button('解除关联', () {
              final r = data.receipts.singleWhere(
                (r) => r.request == last.request,
              );
              prepare('detach', batch(r.batch), r);
            }),
          ] else if (!undone) ...[
            if (b == null) ...[
              const Text('尚未关联 · 批次待核对'),
              if (data.items.isEmpty) const Text('本人药箱暂无批次'),
              for (final r in data.receipts)
                button(
                  '已有流水 · ${summary(r)}',
                  () => prepare('reuse', batch(r.batch), r),
                ),
              if (data.events.isEmpty)
                for (final item in data.items) ...[
                  batchRow(
                    item,
                    status: expiryStatus(item.expiry, DateTime.now()),
                  ),
                  if (item.thousandths > 0)
                    button(
                      '新出库 · 批号 ${item.lot}',
                      () => setState(() {
                        selected = item;
                        amount.clear();
                      }),
                    ),
                ]
              else
                const Text('曾关联过出库，仅可改选已有流水。'),
            ] else ...[
              batchRow(b),
              TextField(
                controller: amount,
                decoration: InputDecoration(
                  labelText: '实际出库数量（${b.unit}），非用药剂量',
                ),
              ),
              button('核对本次出库', () => prepare('new', b)),
              button(
                '重选批次',
                () => setState(() {
                  selected = null;
                  message = '';
                }),
              ),
            ],
          ],
        ],
        button('返回用药记录', widget.onClose),
      ],
    );
  }
}

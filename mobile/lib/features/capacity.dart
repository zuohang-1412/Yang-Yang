import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../api/client.g.dart';
import 'identity/data/identity_repository.dart';

class CapacityPanel extends StatefulWidget {
  const CapacityPanel(this.repo, this.owner, this.refresh, {super.key});
  final IdentityRepository repo;
  final String owner;
  final VoidCallback refresh;
  @override
  State<CapacityPanel> createState() => _CapacityPanelState();
}

class _CapacityPanelState extends State<CapacityPanel> {
  final revision = IdentityRepository.sessionRevision.value;
  bool get valid =>
      mounted && IdentityRepository.sessionRevision.value == revision;
  CapacityState? state;
  CapacityRequest? draft, pending;
  bool busy = false;
  String note = '';
  Future<void> check({bool submit = false}) async {
    if (!valid || busy) return;
    var order = submit ? draft : pending;
    setState(() {
      busy = true;
      if (submit) pending = draft;
      draft = null;
      note = '';
    });
    try {
      if (submit) {
        await widget.repo.saveCapacity(widget.owner, order);
      } else {
        order ??= await widget.repo.pendingCapacity(widget.owner);
        if (!valid) return;
        pending = order;
      }
      final result = await widget.repo.authenticated((a, t) {
        if (!valid) throw StateError('会话已更换');
        return submit ? a.confirmCapacity(order!, t) : a.capacityStatus(t);
      });
      if (!valid || result.owner != widget.owner) return;
      state = result;
      if (order != null) {
        if (result.receipt == order.receipt &&
            result.number == order.number &&
            result.extra == order.extra &&
            result.months == order.months &&
            result.cents == order.cents) {
          note = '已核对本次模拟订单';
          pending = null;
        } else if (result.number >= order.number) {
          note = '当前为其他订单，本次未确认';
          pending = null;
        } else {
          note = '尚未查到原单，可再次查询或重试原单';
          draft = order;
        }
      }
      if (order != null && pending == null) {
        await widget.repo.saveCapacity(widget.owner, null);
      }
      if (valid) widget.refresh();
    } catch (_) {
      note = pending == null ? '暂时无法核对额度' : '结果未知，请先查原单';
      state = null;
    } finally {
      if (valid) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = state, d = draft;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        OutlinedButton(
          onPressed: busy ? null : () => check(),
          child: Text(
            pending != null
                ? '查原单'
                : s == null
                ? '自愿扩容 · 模拟账单'
                : '刷新模拟账单',
          ),
        ),
        if (s?.active == true) const Text("退订请打开家庭共享空间，个人档也可在此办理。"),
        _Migration(
          widget.repo,
          widget.owner,
          widget.refresh,
          key: ValueKey(('migration', widget.owner, s)),
        ),
        FamilySpace(
          widget.repo,
          widget.owner,
          widget.refresh,
          key: ValueKey((widget.owner, s)),
        ),
        if (note.isNotEmpty) Text(note),
        if (s != null && s.number > 0)
          Text(
            '模拟单 #${s.number} · ${s.receipt}\n+${s.extra} GB · 虚构 ¥${s.cents ~/ 100} / ${s.months} 个月 · ${s.active ? "生效中" : "本人此单已到期"}\n到期 ${DateTime.parse(s.expires).toLocal()}。实际额度和期限请查降级迁移。',
          ),
        if (s != null && !busy && !s.active && d == null && pending == null)
          for (final (gb, m, price) in const [
            (50, 1, 3),
            (50, 12, 30),
            (200, 1, 9),
            (200, 12, 90),
          ])
            TextButton(
              onPressed: () => setState(() {
                note = '';
                draft = CapacityRequest(
                  owner: widget.owner,
                  receipt: const Uuid().v4(),
                  number: s.number + 1,
                  extra: gb,
                  months: m,
                  cents: price * 100,
                );
              }),
              child: Text('暂估 +$gb GB · ${m == 1 ? "月付" : "年付"} · 虚构 ¥$price'),
            ),
        if (d != null && !busy) ...[
          Text(
            '${widget.owner} · ${d.extra == 50 ? "个人" : "家庭共享（含本人，共用一池）"}\n免费 5 GB + 暂估 ${d.extra} GB，虚构示例 ¥${d.cents ~/ 100} / ${d.months} 个月。仅模拟，不扣款。',
          ),
          const Text(
            '确认起按 UTC 自然月或年计算，月底无对应日取月末。当期有效，到期降至 5 GB。不自动续购或扩容，不按超额收费。超额暂停新增，给 90 天迁移宽限，期间及之后均可按原权限查看、导出，模拟不删文件。$_rule全部功能免费，内容权限不变。',
          ),
          FilledButton(
            onPressed: () => check(submit: true),
            child: Text(pending == null ? '确认模拟购买' : '重试原单'),
          ),
          if (pending == null)
            TextButton(
              onPressed: () => setState(() => draft = null),
              child: const Text('取消购买'),
            ),
        ],
      ],
    );
  }
}

class FamilySpace extends StatefulWidget {
  const FamilySpace(this.repo, this.owner, this.refresh, {super.key});
  final IdentityRepository repo;
  final String owner;
  final VoidCallback refresh;
  @override
  State<FamilySpace> createState() => _FamilySpaceState();
}

class _FamilySpaceState extends State<FamilySpace> {
  final revision = IdentityRepository.sessionRevision.value;
  bool get valid =>
      mounted && revision == IdentityRepository.sessionRevision.value;
  PoolView? view;
  bool busy = false, failed = false;
  Future<void> load([
    PoolSlot? slot,
    String action = '',
    int gb = 0,
    Bill? bill,
    Term? term,
  ]) async {
    if (!valid || busy) return;
    setState(() {
      busy = true;
      failed = false;
    });
    try {
      final result = await widget.repo.authenticated((a, t) {
        if (!valid) throw StateError('会话变化');
        return slot == null && bill == null && term == null
            ? a.familyPool(t)
            : a.changePool(
                PoolChange(
                  owner: widget.owner,
                  key: term != null ? "term" : bill?.key ?? slot!.key,
                  version: term?.version ?? bill?.version ?? slot!.version,
                  action: action,
                  gb: gb,
                ),
                t,
              );
      });
      if (!valid || result.owner != widget.owner) return;
      view = result;
      widget.refresh();
    } catch (_) {
      failed = true;
      view = null;
    } finally {
      if (valid) setState(() => busy = false);
    }
  }

  Future<void> unsubscribe(Term term) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => ValueListenableBuilder(
        valueListenable: IdentityRepository.sessionRevision,
        builder: (_, value, child) =>
            value == revision && mounted ? child! : const SizedBox.shrink(),
        child: AlertDialog(
          scrollable: true,
          title: const Text('核对退订影响'),
          content: Text(
            '本期 +${term.extra} GB 仍可用至 ${DateTime.parse(term.expires).toLocal()}（本地时间）。到期降至本人 5 GB，按当前用量预计本人超额 ${term.over} 字节。家庭档到期同时停用共享池。超额从到期起宽限 90 天，暂停新增，可导出，不删原件。$_rule 仅记录模拟退订，不改变本期付费交接、家庭成员或文件权限。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('暂不退订'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('确认退订'),
            ),
          ],
        ),
      ),
    );
    if (valid && ok == true) await load(null, 'unsubscribe', 0, null, term);
  }

  String terms(Bill b) =>
      "家庭档 200 GB · ${b.months == 1 ? '月付' : '年付'} · 虚构 ¥${b.cents ~/ 100}\n"
      "生效 ${DateTime.parse(b.effective).toLocal()}\n到期 ${DateTime.parse(b.expires).toLocal()}（本地时间）";

  Future<void> confirm(Bill b) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => ValueListenableBuilder(
        valueListenable: IdentityRepository.sessionRevision,
        builder: (context, value, child) => value == revision && mounted
            ? AlertDialog(
                title: Text(b.sender ? '转移付费人' : '接手付费'),
                content: SingleChildScrollView(
                  child: Text(
                    '${b.sender ? "接手账号" : "原付费人"} · ${b.label}\n${terms(b)}\n仅交接本期模拟付费责任，不再扣费、不自动续费。原件、所有权、访问权和共享管理均不变。生效前未接受则失效。',
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('返回'),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: Text(b.sender ? '确认发出' : '确认接手'),
                  ),
                ],
              )
            : AlertDialog(
                title: const Text('账号已变化，请重新核对'),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('返回'),
                  ),
                ],
              ),
      ),
    );
    if (ok == true && valid) {
      await load(null, b.sender ? 'propose' : 'take', 0, b);
    }
  }

  Future<void> edit(PoolSlot slot) async {
    int? value;
    final gb = await showDialog<int>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: Text(slot.label),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('上限不预占空间。低于已用量时保留原件，暂停新增。'),
              TextField(
                key: const ValueKey('pool-limit'),
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: '上限（1 至 200 GB）'),
                onChanged: (s) =>
                    update(() => value = int.tryParse(s, radix: 10)),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: (value ?? 0) >= 1 && value! <= 200
                  ? () => Navigator.pop(context, value)
                  : null,
              child: const Text('确认上限'),
            ),
          ],
        ),
      ),
    );
    if (gb != null && valid) await load(slot, 'offer', gb);
  }

  @override
  Widget build(BuildContext context) {
    final v = view;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        OutlinedButton(
          onPressed: busy ? null : () => load(),
          child: Text(v == null && !failed ? '家庭共享空间' : '刷新共享空间'),
        ),
        if (failed) const Text('未能核对，请刷新共享空间确认结果。个人扩容与加入共享池不可同时使用。'),
        if (v != null) ...[
          Text('个人已用 ${v.personal} / 5000 字节 · 模拟 1000 字节代表 1 GB'),
          if (v.enabled)
            Text('全家共用 200 GB · 剩余 ${v.remaining} 字节\n本人共享用量 ${v.shared} 字节'),
          if (!v.enabled && v.slots.isEmpty)
            const Text('暂无共享邀请。购买模拟家庭档后可邀请家人。'),
          const Text('先用本人 5 GB。接受后，超出部分计入共享池，购买者仅能查看共享用量。退出或到期保留个人额度和原有导出权。'),
          for (final term in v.terms)
            if (term.cancelled)
              Text(
                '已退订 · 本期仍可用至 ${DateTime.parse(term.expires).toLocal()}，届时降至 5 GB',
              )
            else
              OutlinedButton(
                onPressed: busy ? null : () => unsubscribe(term),
                child: const Text('退订模拟套餐'),
              ),
          for (final b in v.bills) ...[
            const Divider(),
            Text('${b.sender ? "接手账号" : "来自"} · ${b.label}'),
            Text('当前付费人 · ${b.payer}'),
            Text(terms(b)),
            if (b.status == 'ready')
              TextButton(
                onPressed: busy ? null : () => confirm(b),
                child: const Text('转移付费人'),
              )
            else ...[
              Text(switch (b.status) {
                'waiting' => '等待接手确认',
                'scheduled' => '已接受，待生效',
                _ => '付费人已变更',
              }),
              if (!b.sender && b.status == 'waiting') ...[
                FilledButton(
                  onPressed: busy ? null : () => confirm(b),
                  child: const Text('接手付费'),
                ),
                TextButton(
                  onPressed: busy ? null : () => load(null, 'refuse', 0, b),
                  child: const Text('拒绝接手'),
                ),
              ] else if (b.status != 'effective')
                TextButton(
                  onPressed: busy ? null : () => load(null, 'cancel', 0, b),
                  child: const Text('取消交接'),
                ),
            ],
          ],
          for (final slot in v.slots) ...[
            const Divider(),
            Text(slot.label),
            Text(switch (slot.status) {
              'active' => '共享中 · 上限 ${slot.gb} GB · 已用 ${slot.used} 字节',
              'pending' => '待接受 · 上限 ${slot.gb} GB',
              _ => '未共享',
            }),
            if (slot.manager) ...[
              TextButton(
                onPressed: busy ? null : () => edit(slot),
                child: Text(
                  ['active', 'pending'].contains(slot.status) ? '调整上限' : '设限邀请',
                ),
              ),
              if (['active', 'pending'].contains(slot.status))
                TextButton(
                  onPressed: busy ? null : () => load(slot, 'revoke'),
                  child: const Text('撤销共享'),
                ),
            ] else if (slot.status == 'pending') ...[
              FilledButton(
                onPressed: busy ? null : () => load(slot, 'accept'),
                child: const Text('接受共享'),
              ),
              TextButton(
                onPressed: busy ? null : () => load(slot, 'decline'),
                child: const Text('拒绝共享'),
              ),
            ] else
              TextButton(
                onPressed: busy ? null : () => load(slot, 'leave'),
                child: const Text('退出共享'),
              ),
          ],
        ],
      ],
    );
  }
}

const _rule =
    '仅模拟云副本。宽限期内本人两次确认同一清单和规则（至少间隔 24 小时），到期仍超额才可手动复核。按样本编号从大到小整份隔离至不再超额，可能多出部分空间。隔离后不计用量，仍可导出，额度足够可全部恢复。不动手机、自有设备或原件。';

class _Migration extends StatefulWidget {
  const _Migration(this.repo, this.owner, this.refresh, {super.key});
  final IdentityRepository repo;
  final String owner;
  final VoidCallback refresh;
  @override
  State<_Migration> createState() => _MigrationState();
}

class _MigrationState extends State<_Migration> {
  final revision = IdentityRepository.sessionRevision.value;
  bool get valid =>
      mounted && revision == IdentityRepository.sessionRevision.value;
  MigrationView? view;
  bool busy = false;
  int count = 0;
  String error = '';
  Future<void> run(String action) async {
    if (!valid || busy) return;
    setState(() {
      busy = true;
      error = '';
      count = 0;
    });
    try {
      final result = await widget.repo.authenticated((api, t) {
        if (!valid) throw StateError('会话已变化');
        return api.reviewMigration(
          MigrationRequest(
            owner: widget.owner,
            version: view?.version ?? '',
            action: action == 'export' ? 'view' : action,
          ),
          t,
        );
      });
      if (!valid || result.owner != widget.owner) return;
      final changed = view?.version != result.version;
      setState(() => view = result);
      if (action == 'hold' || action == 'restore') widget.refresh();
      if (action == 'export' && changed) throw StateError('清单变化');
      await widget.repo.exportRisk(result, revision, (n) {
        if (valid) setState(() => count = n);
      }, download: action == 'export');
    } catch (_) {
      if (action != 'export') view = null;
      error = action == 'export'
          ? '导出中断或清单变化，请核对后重试。'
          : '未能核对。提醒确认需间隔 24 小时，请刷新迁移清单。';
    } finally {
      if (valid) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final v = view;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        OutlinedButton(
          onPressed: busy ? null : () => run('remind'),
          child: Text(v == null ? '降级迁移与提醒' : '刷新迁移清单'),
        ),
        if (error.isNotEmpty) Text(error),
        if (v != null) ...[
          const Text(_rule),
          Text(
            v.deadline.isEmpty
                ? (v.excess > 0 ? '超额但无法核实降级期限，暂停处理' : '当前未超额')
                : '超额 ${v.excess} 字节 · ${v.days > 0
                      ? "剩余 ${v.days} 天"
                      : v.ready
                      ? "已到期，可复核"
                      : "已到期，条件不足，不处理"}\n截止 ${DateTime.parse(v.deadline).toLocal()}（本地时间）',
          ),
          for (final f in v.files)
            Text('${f.held ? "已隔离" : "受影响"} · 样本 #${f.sample} · ${f.size} 字节'),
          Text('应用内提醒记录 ${v.alerts.length} 条（不代表送达）'),
          for (final n in v.alerts)
            Text('生成提醒 · ${DateTime.parse(n.at).toLocal()}'),
          Text('已确认提醒 ${v.notices.length} 次'),
          for (final n in v.notices)
            Text('本人确认 · ${DateTime.parse(n.at).toLocal()}'),
          if (v.days > 0)
            TextButton(
              onPressed: busy ? null : () => run('ack'),
              child: const Text('已阅读规则和本次提醒'),
            ),
          if (v.files.isNotEmpty) ...[
            Text('本机已读回核对 $count / ${v.files.length} 份，不计异机备份'),
            TextButton(
              onPressed: busy ? null : () => run('export'),
              child: const Text('导出或重试未完成项'),
            ),
          ],
          if (v.ready)
            OutlinedButton(
              onPressed: busy ? null : () => run('hold'),
              child: const Text('复核并隔离超额模拟副本'),
            ),
          if (v.restorable)
            TextButton(
              onPressed: busy ? null : () => run('restore'),
              child: const Text('恢复全部隔离副本'),
            ),
        ],
      ],
    );
  }
}

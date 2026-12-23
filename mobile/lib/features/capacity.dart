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
        if (note.isNotEmpty) Text(note),
        if (s != null && s.number > 0)
          Text(
            '模拟单 #${s.number} · ${s.receipt}\n+${s.extra} GB · 虚构 ¥${s.cents ~/ 100} / ${s.months} 个月 · ${s.active ? "生效中" : "已降回 5 GB"}\n到期 ${DateTime.parse(s.expires).toLocal()}，若超额，迁移宽限至 ${DateTime.parse(s.graceEnd).toLocal()}。',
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
            '${widget.owner} · ${d.extra == 50 ? "个人" : "可家庭共享（本版仅本人，暂不分配或转移）"}\n免费 5 GB + 暂估 ${d.extra} GB，虚构示例 ¥${d.cents ~/ 100} / ${d.months} 个月。仅模拟，不扣款。',
          ),
          const Text(
            '确认起按 UTC 自然月或年计算，月底无对应日取月末。当期有效，到期降至 5 GB。不自动续购或扩容，不按超额收费。超额暂停新增，给 90 天迁移宽限，期间及之后均可按原权限查看、导出，模拟不删文件。全部功能免费，内容权限不变。',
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

import 'repeat_page.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../api/client.g.dart';
import 'identity/data/identity_repository.dart';

class AllowanceLink extends StatelessWidget {
  const AllowanceLink(this.repo, this.owner, {super.key});
  final IdentityRepository repo;
  final String owner;
  @override
  Widget build(BuildContext context) => ListTile(
    leading: const Icon(Icons.savings_outlined),
    title: const Text('家务和零花钱'),
    subtitle: const Text('核对成长奖励与年度回忆，零花钱自己记'),
    onTap: () => Navigator.push(
      context,
      MaterialPageRoute<void>(builder: (_) => _Page(repo, owner)),
    ),
  );
}

class _Page extends StatefulWidget {
  const _Page(this.repo, this.owner);
  final IdentityRepository repo;
  final String owner;
  @override
  State<_Page> createState() => _State();
}

class _State extends State<_Page> with WidgetsBindingObserver {
  final session = IdentityRepository.sessionRevision.value;
  AllowanceBoard? board;
  AllowanceChange? retry;
  String message = '';
  int epoch = 0;
  bool foreground = true, busy = false;
  Timer? timer;
  final title = TextEditingController(),
      amount = TextEditingController(),
      chore = TextEditingController();
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(clear);
    IdentityRepository.receiptScope.addListener(clear);
    load();
  }

  void clear() {
    timer?.cancel();
    epoch++;
    title.clear();
    amount.clear();
    chore.clear();
    setState(() {
      board = null;
      preview = null;

      retry = null;
      busy = false;
      message = '请重新核对家庭与权限';
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    clear();
    if (foreground) load();
  }

  @override
  void dispose() {
    timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(clear);
    IdentityRepository.receiptScope.removeListener(clear);
    title.dispose();
    amount.dispose();
    chore.dispose();
    super.dispose();
  }

  Future<void> load([
    AllowanceChange? command,
    bool poll = false,
    GrowthChange? growth,
  ]) async {
    if (!foreground ||
        busy ||
        session != IdentityRepository.sessionRevision.value) {
      return;
    }
    timer?.cancel();
    final ticket = ++epoch;
    if (!poll) {
      setState(() {
        busy = true;
        message = '';
      });
    }
    try {
      final next = await widget.repo
          .authenticatedOwner(
            widget.owner,
            (api, t) => growth != null
                ? api.changeGrowthMemory(growth, t)
                : command == null
                ? api.allowanceBoard(t)
                : api.changeAllowance(command, t),
          )
          .timeout(const Duration(seconds: 8));
      if (!mounted || ticket != epoch) return;
      if (!poll) clear();
      setState(() {
        final old = preview;
        if (old != null &&
            !next.memories.any(
              (m) =>
                  m.kind == old.kind &&
                  m.key == old.key &&
                  m.revision == old.revision &&
                  m.year == old.year &&
                  m.state == 'picked' &&
                  m.partner.asChild &&
                  m.partner.link.roster == old.partner.link.roster &&
                  partner(m.partner) == partner(old.partner),
            )) {
          preview = null;
        }
        board = next;
        message = '';
      });
      timer = Timer(const Duration(seconds: 5), () => load(null, true));
    } catch (_) {
      if (!mounted || ticket != epoch) return;
      clear();
      setState(() {
        retry = command;
        message = growth != null
            ? '回忆状态可能已变化，请重新核对后再操作'
            : '暂时无法核对，请检查网络、设备信任和家人资格';
      });
    }
  }

  Widget button(String label, VoidCallback action) =>
      OutlinedButton(onPressed: busy ? null : action, child: Text(label));
  void send(String action, {ChorePeer? peer, ChoreCard? task}) {
    if (busy) return;
    final link = task?.partner ?? peer;
    final text = task?.title ?? (link == null ? title : chore).text.trim();
    final cents = link == null ? allowanceCents(amount.text) : 0;
    if (text.isEmpty || text.runes.length > 48 || cents == null) {
      setState(() => message = '请填写 1 至 48 字，金额为 0.01 至 9999999.99 元，最多两位小数');
      return;
    }
    load(
      AllowanceChange(
        key: task?.key ?? const Uuid().v4(),
        peer: [if (link != null) link.link],
        action: action,
        title: text,
        cents: cents,
      ),
    );
  }

  String money(int n) =>
      "${n < 0 ? '-' : ''}${n.abs() ~/ 100}.${(n.abs() % 100).toString().padLeft(2, '0')} 元";
  static const labels = {'income': '收入', 'expense': '支出', 'wish': '储蓄愿望'};
  static const states = {
    'offer': '待回应',
    'accept': '已约定',
    'decline': '已拒绝',
    'done': '待家长确认',
    'confirm': '已完成',
  };
  String partner(ChorePeer p) =>
      '${p.link.home} · ${p.name} · ${(p.asChild ? p.link.parentMember : p.link.childMember).substring(0, 6)}';

  GrowthMemory? preview;
  int? year;

  Widget annual(AllowanceBoard data) {
    final years = data.memories.map((m) => m.year).toSet().toList()
      ..sort((a, b) => b.compareTo(a));
    final selected = years.contains(year) ? year : years.firstOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(),
        Text(
          '我的成长星 · ${data.stars} 颗',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        Text('家务勋章 · ${data.stars} 枚'),
        const Text('双方确认后，每项得一颗星和一枚勋章，不增加零花钱。'),
        const Divider(),
        Text('年度回忆', style: Theme.of(context).textTheme.titleLarge),
        const Text(
          '按北京时间的家务确认日或专注开始日挑选。只收录已完成且授权的专注片段。逐项分享给原家长，移除同时撤回年度分享，保留原记录和奖励。',
        ),
        if (years.isEmpty) const Text('暂无可查看的年度素材'),
        Wrap(
          spacing: 8,
          children: [
            for (final y in years)
              ChoiceChip(
                label: Text('$y 年'),
                selected: selected == y,
                onSelected: busy
                    ? null
                    : (_) => setState(() {
                        year = y;
                        preview = null;
                      }),
              ),
          ],
        ),
        for (final m in data.memories.where((m) => m.year == selected))
          memoryCard(m),
      ],
    );
  }

  Widget memoryCard(GrowthMemory m) {
    final own = m.partner.asChild;
    final available = m.state == 'available';
    final sharing = preview?.kind == m.kind && preview?.key == m.key;
    void change(String action) => load(
      null,
      false,
      GrowthChange(
        kind: m.kind,
        key: m.key,
        peer: m.partner.link,
        year: m.year,
        revision: m.revision,
        action: action,
      ),
    );
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '${own
                  ? available
                        ? "可收录"
                        : m.state == "shared"
                        ? "已分享"
                        : "仅自己"
                  : "收到"} · ${m.title}',
            ),
            Text('来源 · ${m.year} 年${m.kind} · ${partner(m.partner)}'),
            if (own && available) button('收录${m.kind}', () => change('pick')),
            if (own && !available) ...[
              if (m.state == 'picked' && !sharing)
                button('预览分享', () => setState(() => preview = m)),
              if (sharing) ...[
                Text('分享预览 · ${m.year} 年${m.kind}「${m.title}」'),
                Text('仅发给 ${partner(m.partner)} · ${m.partner.link.publicId}'),
                button('取消预览', () => setState(() => preview = null)),
                button('确认分享这一项', () => change('share')),
              ],
              button('移出年度回忆', () => change('remove')),
            ],
          ],
        ),
      ),
    );
  }

  Widget card(ChoreCard r) => Card(
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(partner(r.partner)),
          Text('${r.title} · ${states[r.state]}'),
          if (r.state == 'offer' && !r.mine)
            Wrap(
              children: [
                button('接受家务', () => send('accept', task: r)),
                button('拒绝家务', () => send('decline', task: r)),
              ],
            ),
          if (r.state == 'accept')
            button(
              '重复家务提醒',
              () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) =>
                      RepeatPage(widget.repo, source: choreSource(r)),
                ),
              ),
            ),
          if (r.state == 'accept' && r.partner.asChild)
            button('我做完了', () => send('done', task: r)),
          if (r.state == 'done' && !r.partner.asChild)
            button('确认完成', () => send('confirm', task: r)),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final data = board;
    final balance =
        data?.entries.fold<int>(
          0,
          (sum, e) =>
              sum +
              (e.action == 'income'
                  ? e.cents
                  : e.action == 'expense'
                  ? -e.cents
                  : 0),
        ) ??
        0;
    return Scaffold(
      appBar: AppBar(title: const Text('家务和零花钱')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('完成家务不会自动入账。个人收支和愿望仅自己可见，不涉及支付。'),
            if (message.isNotEmpty) Text(message),
            if (busy) const LinearProgressIndicator(),
            if (retry != null) button('按原请求重试', () => load(retry)),
            button('重新核对', load),
            if (data != null) ...[
              annual(data),
              if (data.choices.isNotEmpty) ...[
                TextField(
                  controller: chore,
                  enabled: !busy,
                  decoration: const InputDecoration(labelText: '一起约定的家务'),
                ),
                for (final p in data.choices)
                  button('邀请 ${partner(p)}', () => send('offer', peer: p)),
                for (final r in data.tasks) card(r),
              ] else
                const Text('暂无可共同约定家务的家人'),
              const Divider(),
              Text(
                '我的零花钱 · ${money(balance)}',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              TextField(
                controller: title,
                enabled: !busy,
                decoration: const InputDecoration(labelText: '用途或愿望'),
              ),
              TextField(
                controller: amount,
                enabled: !busy,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(labelText: '金额（元）'),
              ),
              Wrap(
                children: [
                  for (final e in labels.entries)
                    button('记${e.value}', () => send(e.key)),
                ],
              ),
              for (final e in data.entries)
                ListTile(
                  title: Text('${labels[e.action]} · ${e.title}'),
                  subtitle: Text(money(e.cents)),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

int? allowanceCents(String input) {
  if (!RegExp(r'^(0|[1-9][0-9]{0,6})(\.[0-9]{1,2})?$').hasMatch(input)) {
    return null;
  }
  final parts = input.split('.');
  final cents =
      int.parse(parts.first) * 100 +
      (parts.length == 1 ? 0 : int.parse(parts.last.padRight(2, '0')));
  return cents > 0 ? cents : null;
}

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../../identity/data/identity_repository.dart';
import '../../sleep.dart';
import '../../sleep_totals.dart';

List<CareInvitation> sleepAccess(
  ElderTie tie,
  List<CareInvitation> grants,
  DateTime now,
) => grants
    .where(
      (g) =>
          tie.relationId.isNotEmpty &&
          g.relationId == tie.relationId &&
          g.direction == 'received' &&
          g.category == 'sleep' &&
          g.status == 'accepted' &&
          (g.historyMs == 0 || g.takenAt.isNotEmpty) &&
          !now.isBefore(DateTime.parse(g.startsAt)) &&
          now.isBefore(DateTime.parse(g.endsAt)),
    )
    .toList();

class SiblingCare extends ConsumerStatefulWidget {
  const SiblingCare(this.home, {super.key});
  final ElderFamily home;
  @override
  ConsumerState<SiblingCare> createState() => _SiblingState();
}

class _SiblingState extends ConsumerState<SiblingCare>
    with WidgetsBindingObserver {
  final revision = IdentityRepository.sessionRevision.value;
  final scope = IdentityRepository.receiptScope.value;
  ElderTie? selected;
  CareInvitation? active;
  String summary = '', notice = '';
  int epoch = 0;
  Timer? expiry, poll;
  bool get live =>
      mounted &&
      scope == IdentityRepository.receiptScope.value &&
      revision == IdentityRepository.sessionRevision.value;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(clear);
    IdentityRepository.receiptScope.addListener(clear);
  }

  void clear() {
    epoch++;
    poll?.cancel();
    expiry?.cancel();
    if (mounted) {
      setState(() {
        active = null;
        selected = null;
        summary = notice = '';
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      clear();
    }
  }

  @override
  void dispose() {
    IdentityRepository.sessionRevision.removeListener(clear);
    IdentityRepository.receiptScope.removeListener(clear);
    WidgetsBinding.instance.removeObserver(this);
    poll?.cancel();
    expiry?.cancel();
    super.dispose();
  }

  String label(ElderTie tie) {
    final distinct =
        widget.home.ties
            .where((t) => t.invitationTail == tie.invitationTail)
            .length ==
        1;
    return '${widget.home.familyName} · ${tie.childName} · ${distinct ? tie.invitationTail : tie.relationId}';
  }

  Future<void> choose(ElderTie tie) async {
    if (!live) return;
    final repo = ref.read(identityProvider);
    final seq = ++epoch;
    poll?.cancel();
    expiry?.cancel();
    setState(() {
      selected = tie;
      active = null;
      summary = '正在核对授权…';
    });
    try {
      await repo.authenticated((api, token) async {
        final homes = await api.myElderFamilies(token);
        if (!live || epoch != seq) return;
        if (!homes.items.any(
          (h) =>
              h.familyName == widget.home.familyName &&
              h.ties.any(
                (t) =>
                    t.relationId == tie.relationId &&
                    t.childName == tie.childName,
              ),
        )) {
          setState(() => summary = '关系已变化，请返回重新选择');
          return;
        }
        final grants = (await api.careGrants(token)).items;
        if (!live || epoch != seq) return;
        for (final g in grants.where(
          (g) =>
              g.direction == 'received' &&
              g.category == 'sleep' &&
              g.relationId.isNotEmpty,
        )) {
          final owner = widget.home.ties
              .where((t) => t.relationId == g.relationId)
              .firstOrNull;
          if (owner != null &&
              await repo.sleepDraft(g.grantId, revision) != null &&
              live &&
              epoch == seq) {
            setState(() => notice = '${label(owner)} 有未提交草稿，仅可按原授权补交');
            break;
          }
        }
        if (!live || epoch != seq) return;
        final options = sleepAccess(tie, grants, DateTime.now());
        options.sort(
          (a, b) => a.access == b.access
              ? 0
              : a.access == 'record'
              ? -1
              : 1,
        );
        final g = options.firstOrNull;
        if (g == null) {
          setState(() => summary = '未获午睡照护授权，暂无可见待办和趋势');
          return;
        }
        final result = await api.sleepCurrent(
          FeedScope(target: g.grantId),
          token,
        );
        if (!live || epoch != seq) return;
        final remaining = DateTime.parse(g.endsAt).difference(DateTime.now());
        if (remaining <= Duration.zero) {
          clear();
          return;
        }
        final totals = <String, int>{};
        for (final row in result.history) {
          sleepMinutes(row)
              .forEach((date, min) => totals[date] = (totals[date] ?? 0) + min);
        }
        final dates = totals.keys.toList()..sort();
        expiry = Timer(remaining, clear);
        poll = Timer(const Duration(seconds: 5), () {
          if (live &&
              seq == epoch &&
              (ModalRoute.of(context)?.isCurrent ?? false)) {
            choose(tie);
          }
        });
        setState(() {
          active = g;
          summary =
              '待办 · ${result.items.isEmpty ? "暂无" : "核对醒来时间"}\n睡眠趋势 · ${dates.isEmpty ? "暂无已结束记录" : dates.reversed.take(7).map((d) => "$d ${totals[d]} 分钟").join("\n")}';
        });
      });
    } catch (_) {
      if (live && epoch == seq) setState(() => summary = '尚未核实授权，请联网重试');
    }
  }

  Future<void> open(CareInvitation g, ElderTie tie) async {
    if (!live ||
        active != g ||
        !DateTime.now().isBefore(DateTime.parse(g.endsAt))) {
      return;
    }
    final repo = ref.read(identityProvider);
    poll?.cancel();
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => SleepPage(
          repo,
          g.grantId,
          label(tie),
          key: ValueKey(g.grantId),
          write: g.access == 'record',
          endsAt: DateTime.parse(g.endsAt),
        ),
      ),
    );
    if (!live || selected != tie) return;
    final seq = ++epoch;
    setState(() {
      active = null;
      summary = '';
    });
    try {
      final pending = await repo.sleepDraft(g.grantId, revision);
      if (!live || epoch != seq) return;
      setState(
        () => notice = pending == null ? '' : '${label(tie)} 有未提交草稿，仅可按原授权补交',
      );
      await choose(tie);
    } catch (_) {
      if (live && epoch == seq) setState(() => notice = '未能读取本机草稿，请重新核对');
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!live) return const SizedBox.shrink();
    final tie = selected, g = active;
    return Scaffold(
      appBar: AppBar(title: const Text('午睡照护')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text(
            widget.home.familyName,
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const Text('选择孩子，逐人核对睡眠授权'),
          for (final t in widget.home.ties)
            OutlinedButton(
              onPressed: () => choose(t),
              child: Text(
                '${t.childName} · 邀请尾号 ${t.invitationTail}${widget.home.ties.where((e) => e.invitationTail == t.invitationTail).length > 1 ? " · ${t.relationId}" : ""}',
              ),
            ),
          if (notice.isNotEmpty) Text(notice),
          if (tie != null) ...[
            const Divider(),
            Text('当前 · ${label(tie)}'),
            Text(summary),
            if (g != null)
              FilledButton(
                onPressed: () => open(g, tie),
                child: Text(g.access == 'record' ? '记午睡' : '查看睡眠'),
              ),
          ],
        ],
      ),
    );
  }
}

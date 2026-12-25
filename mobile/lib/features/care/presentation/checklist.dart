import '../../care_trends.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import "../../../api/transport.dart";
import '../../identity/data/identity_repository.dart';
import 'care_form.dart';

class Checklist extends StatefulWidget {
  const Checklist(this.repo, this.grant, {super.key});
  final IdentityRepository repo;
  final CareInvitation grant;
  @override
  State<Checklist> createState() => _ChecklistState();
}

class _ChecklistState extends State<Checklist> with WidgetsBindingObserver {
  final revision = IdentityRepository.sessionRevision.value;
  final scope = IdentityRepository.receiptScope.value;
  Timer? expiry, poll;
  bool closed = false, shiftOnly = false, failed = false;
  ChecklistResult? rows;
  final picks = <String>{};
  bool reviewing = false, sending = false;
  int generation = 0, version = 0;
  bool editing = false, changed = false;
  DateTime get end => DateTime.parse(widget.grant.endsAt);
  bool get live =>
      mounted &&
      !closed &&
      DateTime.now().isBefore(end) &&
      revision == IdentityRepository.sessionRevision.value &&
      scope == IdentityRepository.receiptScope.value;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(close);
    IdentityRepository.receiptScope.addListener(close);
    expiry = Timer(end.difference(DateTime.now()), close);
    refresh();
  }

  void close() {
    if (!mounted || closed) return;
    poll?.cancel();
    setState(() {
      closed = true;
      rows = null;
      picks.clear();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) close();
  }

  @override
  void dispose() {
    poll?.cancel();
    expiry?.cancel();
    IdentityRepository.sessionRevision.removeListener(close);
    IdentityRepository.receiptScope.removeListener(close);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> refresh({bool send = false}) async {
    if (!live || sending) return;
    poll?.cancel();
    final run = ++generation;
    final id = widget.grant.grantId;
    if (send) {
      setState(() {
        sending = true;
        reviewing = false;
        rows = null;
      });
    }
    try {
      final next = await widget.repo
          .authenticated((api, token) async {
            if (!live || run != generation) throw const ApiFailure('stale');
            if (send) {
              return api.sendChecklist(
                ChecklistSend(
                  grantId: id,
                  version: version,
                  selection: [for (final key in picks) ChecklistKey(key: key)],
                ),
                token,
              );
            }
            if (editing) {
              return api.checklistCandidates(
                CareRevocation(grantId: id),
                token,
              );
            }
            return api.careChecklist(CareRevocation(grantId: id), token);
          })
          .timeout(const Duration(seconds: 5));
      if (!live || run != generation) return;
      setState(() {
        sending = false;
        final count = picks.length;
        picks.retainAll(next.items.map((i) => i.key));
        changed = !send && version != next.version && count > 0;
        if (send || changed || (next.sent && !editing)) {
          editing = false;
          picks.clear();
        }
        if (changed && next.sent) {
          rows = ChecklistResult(
            items: next.items.where((i) => i.selected).toList(),
            sent: true,
            version: next.version,
          );
          reviewing = false;
          version = next.version;
          return;
        }
        version = next.version;
        if (count != picks.length) reviewing = false;
        rows = next;
      });
      poll = Timer(const Duration(seconds: 5), refresh);
    } catch (e) {
      if (!live || run != generation) return;
      if (e is ApiFailure && e.code != 'network' && e.code != 'care_changed') {
        close();
        return;
      }
      setState(() {
        rows = null;
        failed = true;
        reviewing = false;
        sending = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('交班清单'),
      leading: TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('返回'),
      ),
    ),
    body: !live
        ? const Center(child: Text('请返回重新核对授权'))
        : failed
        ? Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('暂时无法确认。仅在本页保留选择，联网后不会自动发送。'),
                TextButton(
                  onPressed: () {
                    setState(() => failed = false);
                    refresh();
                  },
                  child: const Text('清单已隐藏，重新核权'),
                ),
              ],
            ),
          )
        : rows == null
        ? const Center(child: CircularProgressIndicator())
        : content(widget.grant, rows!),
  );

  Widget content(CareInvitation g, ChecklistResult data) {
    final start = DateTime.parse(g.startsAt);
    final from = shiftOnly || g.historyMs == 0
        ? start
        : DateTime.fromMillisecondsSinceEpoch(g.historyMs);
    final visible = data.items.where((r) {
      final at = DateTime.parse(r.occurred);
      return !at.isBefore(from) &&
          at.isBefore(end) &&
          (!reviewing || picks.contains(r.key));
    }).toList();
    final originals = visible.where((r) => !r.todo).toList()
      ..sort(
        (a, b) =>
            DateTime.parse(b.occurred).compareTo(DateTime.parse(a.occurred)),
      );
    final owner = g.direction == 'sent';
    if (!owner && !data.sent) return const Center(child: Text('尚未收到交班清单'));
    final editable = owner && (!data.sent || editing);
    void period(bool value) => setState(() {
      if (shiftOnly != value) picks.clear();
      shiftOnly = value;
    });
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          '${owner ? "预览" : "接收"} · ${g.recipientName} · ${g.familyName} · ${g.childName} · ${categoryTitle(g.category)}',
        ),
        Text(
          '可读 · ${historyLabel(g.historyMs, g.startsAt)} 至 ${careTime(g.endsAt)}\n本班 · ${careTime(g.startsAt)} 至 ${careTime(g.endsAt)}',
        ),
        if (g.category == 'sleep') const Text('按入睡时间筛选，已结束睡眠最多显示最近 30 次。'),
        if (data.sent && !editing)
          Text(owner ? '已发送 · 仅显示仍有效的所选项' : '已收到 · 仅显示仍有效的所选项'),
        Forecast(
          widget.repo,
          originals.map((r) => DateTime.parse(r.occurred).toLocal()),
          categoryTitle(g.category),
        ),
        if (originals.isNotEmpty)
          LocalBrief(
            key: ValueKey(originals.first.key),
            latest: originals.first,
            pending: visible.length - originals.length,
          ),
        if (changed) const Text('清单已更新，请重新核对。'),
        if (data.sent && owner && !editing)
          TextButton(
            onPressed: () {
              setState(() {
                editing = true;
                rows = null;
                shiftOnly = false;
              });
              refresh();
            },
            child: const Text('重新选发'),
          ),
        if (editing) const Text('发送后将替换原清单，请勾选全部希望保留的条目。'),
        if (!reviewing)
          Wrap(
            spacing: 8,
            children: [
              ChoiceChip(
                label: const Text('全部可读时段'),
                selected: !shiftOnly,
                onSelected: (_) => period(false),
              ),
              ChoiceChip(
                label: const Text('仅本班'),
                selected: shiftOnly,
                onSelected: (_) => period(true),
              ),
            ],
          ),
        if (editable) ...[
          const Text('每次最多 100 项。切换时段会清空选择，返回可重新选人。'),
          FilledButton(
            onPressed: picks.isEmpty
                ? null
                : reviewing
                ? () => refresh(send: true)
                : () => setState(() => reviewing = true),
            child: Text(reviewing ? '确认发送' : '核对所选'),
          ),
          if (reviewing)
            TextButton(
              onPressed: () => setState(() => reviewing = false),
              child: const Text('重新选择'),
            ),
        ],
        for (final todo in [false, true]) ...[
          const Divider(),
          Text(
            '${todo ? "待办" : "实记"} · ${visible.where((r) => r.todo == todo).length} ${todo ? "项" : "条"}',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          if (!todo && !visible.any((r) => !r.todo)) const Text('暂无记录'),
          for (final r in visible.where((r) => r.todo == todo))
            if (editable && !reviewing)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(r.detail),
                subtitle: Text(
                  r.todo
                      ? careTime(r.occurred)
                      : '${careTime(r.occurred)}${r.ended.isEmpty ? "" : " · 醒来 ${careTime(r.ended)}"}',
                ),
                value: picks.contains(r.key),
                onChanged: !picks.contains(r.key) && picks.length >= 100
                    ? null
                    : (v) => setState(() {
                        if (v == true) {
                          picks.add(r.key);
                        } else {
                          picks.remove(r.key);
                        }
                      }),
              )
            else
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(r.detail),
                subtitle: Text(
                  r.todo
                      ? careTime(r.occurred)
                      : '${careTime(r.occurred)}${r.ended.isEmpty ? "" : " · 醒来 ${careTime(r.ended)}"}',
                ),
              ),
        ],
        const Text('待办来自未接手的授权或未结束的睡眠，不会写入实记。'),
      ],
    );
  }
}

String exactTime(String value) => DateTime.parse(value).toLocal().toString();

class LocalBrief extends StatefulWidget {
  const LocalBrief({super.key, required this.latest, required this.pending});
  final ChecklistItem latest;
  final int pending;
  @override
  State<LocalBrief> createState() => _LocalBriefState();
}

class _LocalBriefState extends State<LocalBrief> {
  bool expanded = false;
  @override
  Widget build(BuildContext context) {
    final r = widget.latest;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('本机整理 · 最近实记 ${careTime(r.occurred)} · 待核对 ${widget.pending} 项'),
        Text(
          '仅按当前清单整理，不外发。逐条交接无需启用模型。',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        TextButton(
          onPressed: () => setState(() => expanded = !expanded),
          child: Text(expanded ? '收起原记录' : '回查最近原记录'),
        ),
        if (expanded)
          Text(
            '原记录 · ${r.detail}\n发生时间 · ${exactTime(r.occurred)}${r.ended.isEmpty ? "" : "\n醒来时间 · ${exactTime(r.ended)}"}',
          ),
      ],
    );
  }
}

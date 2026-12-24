import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../api/client.g.dart';
import '../api/transport.dart';
import 'identity/data/identity_repository.dart';

class PauseReview extends StatefulWidget {
  const PauseReview(
    this.repo,
    this.owner,
    this.revision, {
    super.key,
    required this.enabled,
  });
  final IdentityRepository repo;
  final String owner;
  final int revision;
  final bool enabled;

  @override
  State<PauseReview> createState() => _PauseReviewState();
}

class _PauseReviewState extends State<PauseReview> {
  final scope = IdentityRepository.receiptScope.value;
  bool busy = false;
  String? message;
  List<String>? history;
  Map<String, String>? homes;
  String? home;
  List<DepartureCard> cards = [];
  final kept = <String, String>{};
  DepartureCard? confirming;
  Timer? expiry;

  @override
  void dispose() {
    expiry?.cancel();
    super.dispose();
  }

  bool active() =>
      mounted &&
      widget.enabled &&
      scope == IdentityRepository.receiptScope.value &&
      widget.revision == IdentityRepository.sessionRevision.value;

  Future<void> run(Future<void> Function() work, {bool local = false}) async {
    if (busy || !active()) return;
    setState(() {
      busy = true;
      message = null;
      confirming = null;
    });
    try {
      await work();
    } catch (_) {
      if (!mounted) return;
      clear();
      history = null;
      if (local) {
        message = '未能读取个人记录，请重试';
      } else {
        message = '未能核实安排。请联网重新核对权限和最新状态，未自动重试。';
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void clear() {
    expiry?.cancel();
    cards = [];
    homes = null;
    home = null;
    kept.clear();
    confirming = null;
  }

  void readHistory() => run(() async {
    final rows = <String>[];
    for (final kind in [null, ...TimerKind.values]) {
      final title = kind == null ? '经期记录' : '${kind.label}计时 · 北京时间';
      try {
        final records = await widget.repo.periods(
          widget.owner,
          widget.revision,
          timer: kind,
          history: true,
          active: active,
        );
        rows.add(title);
        if (records.isEmpty) rows.add('暂无记录');
        for (final (start, end) in records) {
          rows.add('$start 至 ${end.isEmpty ? "未记结束" : end}');
        }
      } on ApiFailure {
        rethrow;
      } catch (_) {
        await verify();
        rows.add('$title · 无法读取');
      }
    }
    try {
      final letters = await widget.repo.letters(
        widget.owner,
        widget.revision,
        active: active,
      );
      rows.add('原信 · ${letters.length} 封');
      for (final letter in letters) {
        rows.add('${letter.date}\n${letter.body}');
      }
    } on ApiFailure {
      rethrow;
    } catch (_) {
      rows.add('原信 · 无法读取');
    }
    await verify();
    history = rows;
  }, local: true);

  Future<void> verify() async {
    if (!active() ||
        await widget.repo.personalStage(widget.owner, widget.revision) !=
            PersonalStage.off ||
        !active()) {
      throw StateError('session');
    }
  }

  void load() => run(() async {
    clear();
    await verify();
    final result = await widget.repo.authenticated(
      (a, t) => a.readCalendar(const CalendarSearch(query: ''), t),
    );
    await verify();
    homes = {for (final h in result.items) h.selfRef: h.name};
    if (homes!.isEmpty) message = '暂无可核对的家庭';
  });

  void refresh(String id, [DepartureCard? choice]) => run(() async {
    expiry?.cancel();
    cards = [];
    if (id != home) kept.clear();
    home = id;
    await verify();
    final request = ScheduleRequest(
      owner: id,
      action: choice == null
          ? 'read'
          : choice.state == 'pending'
          ? 'withdraw'
          : 'cancel',
      token: choice?.token ?? '',
    );
    final result = await widget.repo.authenticated(
      (a, t) => a.departureTasks(request, t),
    );
    await verify();
    if (choice != null) {
      final state = choice.state == 'pending' ? 'withdrawn' : 'cancelled';
      if (!result.cards.any(
        (c) => !c.incoming && c.token == choice.token && c.state == state,
      )) {
        throw StateError('changed');
      }
      message = state == 'withdrawn' ? '已撤回这份邀请' : '已取消这次陪同';
    }
    cards = result.cards
        .where(
          (c) => !c.incoming && (c.state == 'pending' || c.state == 'accepted'),
        )
        .toList();
    // Never retain an unverified list or confirmation while away from the server.
    expiry = Timer(const Duration(seconds: 30), () {
      if (mounted) {
        setState(() {
          clear();
          message = '请重新核对最新安排';
        });
      }
    });
  });

  Widget button(String label, VoidCallback action) => OutlinedButton(
    onPressed: busy || !widget.enabled ? null : action,
    child: Text(label),
  );

  List<Widget> item(DepartureCard c) {
    final pending = c.state == 'pending';
    final action = pending ? '撤回邀请' : '取消陪同';
    return [
      const Divider(),
      Text('安排编号 · ${c.token.substring(0, c.token.length.clamp(0, 8))}'),
      Text('${pending ? "等待接受" : "已约好"} · ${c.peer}'),
      Text(
        '${DateTime.fromMillisecondsSinceEpoch(c.start).toString().substring(0, 16)} 本地时间 · ${c.place}',
      ),
      if (confirming == c) ...[
        Text('仅向 ${c.peer} 显示「${pending ? "已撤回" : "已取消"}」，不说明原因。'),
        button('确认$action', () => refresh(home!, c)),
        button('返回核对', () => setState(() => confirming = null)),
      ] else ...[
        button(
          kept[c.token] == c.state ? '本次已选保留' : '保留这项',
          () => setState(() {
            confirming = null;
            kept[c.token] = c.state;
          }),
        ),
        button(action, () => setState(() => confirming = c)),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Text('阶段推荐和提醒已关闭。已分享的安排默认保留，可逐项处理。'),
      if (history == null)
        button('只读查看原记录', readHistory)
      else ...[
        button('收起原记录', () => setState(() => history = null)),
        for (final row in history!) Text(row),
      ],
      button('联网核对我发出的陪同', load),
      if (message != null) Text(message!),
      if (homes != null)
        for (final h in homes!.entries)
          button(
            '核对 · ${h.value} · ${h.key.substring(0, 8)}',
            () => refresh(h.key),
          ),
      if (home != null && !busy) ...[
        Text('当前家庭 · ${homes![home]} · ${home!.substring(0, 8)}'),
        if (cards.isEmpty) const Text('没有待处理的邀请或约定'),
        for (final card in cards) ...item(card),
      ],
    ],
  );
}

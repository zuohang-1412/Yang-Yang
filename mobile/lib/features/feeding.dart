import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../api/client.g.dart';
import '../api/transport.dart';
import 'care/data/shift_watch.dart';
import 'identity/data/identity_repository.dart';
import 'lock_entry.dart';
import 'food_trial.dart';
import 'food_batch.dart';

part 'milk.dart';
part 'food_packages.dart';
part 'baby_recipes.dart';

class FeedingPage extends StatefulWidget {
  const FeedingPage(
    this.repo,
    this.target,
    this.label, {
    super.key,
    this.write = true,
    this.endsAt,
  });
  final IdentityRepository repo;
  final String target, label;
  final bool write;
  final DateTime? endsAt;
  @override
  State<FeedingPage> createState() => _FeedingState();
}

class _FeedingState extends State<FeedingPage> with WidgetsBindingObserver {
  final amount = TextEditingController(),
      note = TextEditingController(),
      feeder = TextEditingController();
  final dish = TextEditingController(), ingredients = TextEditingController();
  bool trial = false;
  bool actualOnly = false;
  String? query;
  String unit = '毫升', message = '', requestId = const Uuid().v4();
  final timerEntry = LockEntry();
  bool obscured = false;
  bool timing = false;
  bool denied = false;
  String? draftId;
  Timer? expiry;
  ShiftWatch? watch;
  DateTime occurred = DateTime.now();
  FeedHistory? history;
  bool busy = true, closed = false;
  final revision = IdentityRepository.sessionRevision.value;
  final scope = IdentityRepository.receiptScope.value;
  bool get live =>
      mounted &&
      !closed &&
      revision == IdentityRepository.sessionRevision.value &&
      scope == IdentityRepository.receiptScope.value &&
      !(widget.endsAt?.isBefore(DateTime.now()) ?? false);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(close);
    IdentityRepository.receiptScope.addListener(close);
    final end = widget.endsAt;
    watch = ShiftWatch(
      () => live && !busy && (ModalRoute.of(context)?.isCurrent ?? false),
      (epoch) async {
        await widget.repo.authenticated((api, token) async {
          if (!watch!.accepts(epoch)) return;
          final data = await api.feedHistory(
            FeedScope(target: widget.target),
            token,
          );
          if (!watch!.accepts(epoch)) return;
          final first = watch!.last == null;
          final saved = first
              ? await widget.repo.feedingDraft(widget.target, revision)
              : null;
          if (!watch!.accepts(epoch)) return;
          setState(() {
            if (watch!.stale) message = draftId == null ? '' : '待核验草稿，请先核对重复记录';
            if (first) restore(saved);
            history = FeedHistory(items: data.items, conflict: candidate);
            denied = false;
            sync(notify: true);
          });
        });
      },
      close,
      () => setState(() {
        history = null;
        query = null;
        message = '';
      }),
    );
    if (end != null) expiry = Timer(end.difference(DateTime.now()), close);
    run('load');
  }

  bool edited = false;
  void restore(FeedRequest? draft) {
    if (draft != null && edited && draftId == null) {
      message = '另有未发送草稿。当前输入已保留，返回重开可核对原草稿。';
      return;
    }
    draftId = draft?.requestId;
    if (draft != null &&
        widget.write &&
        amount.text.isEmpty &&
        note.text.isEmpty &&
        feeder.text.isEmpty) {
      amount.text = draft.unit == '分钟'
          ? draft.amount.toInt().toString()
          : draft.amount.toString();
      feeder.text = draft.feeder;
      final food = FoodTrial.read(draft.note);
      trial = food != null && draft.unit != '分钟';
      dish.text = food?.name ?? '';
      ingredients.text = food?.ingredients ?? '';
      note.text = trial ? food!.observation : draft.note;
      unit = draft.unit;
      occurred = DateTime.parse(draft.occurred).toLocal();
      requestId = draft.requestId;
      message = '待核验草稿，请核对后再保存';
    }
  }

  String candidate = '';
  void sync({bool notify = false}) {
    if (candidate.isNotEmpty &&
        !history!.items.any((r) => r.id == candidate && r.mergedInto.isEmpty)) {
      candidate = '';
      message = '原合并记录已变化，请重新核对后保存';
    }

    watch!.sync(history!.items.map((r) => r.id), notify: notify);
  }

  void close() {
    timerEntry.clear();
    watch?.cancel();
    if (!mounted || closed) return;
    setState(() => closed = true);
    if (ModalRoute.of(context)?.isCurrent ?? false) Navigator.pop(context);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      if (timerEntry.choice == LockChoice.timer && live) {
        setState(() => obscured = true);
      } else {
        close();
      }
    } else if (state == AppLifecycleState.resumed && obscured) {
      recheck();
    }
  }

  Future<void> recheck() async {
    try {
      await widget.repo.authenticated(
        (a, t) => a.milkHistory(FeedScope(target: widget.target), t),
      );
      await timerEntry.consume();
      if (live &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        setState(() => obscured = false);
      }
    } catch (_) {
      close();
    }
  }

  @override
  void dispose() {
    timerEntry.clear();
    watch?.cancel();
    expiry?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(close);
    IdentityRepository.receiptScope.removeListener(close);
    for (final c in [amount, note, feeder, dish, ingredients]) {
      c.dispose();
    }
    super.dispose();
  }

  void edit([String? value]) {
    setState(() {
      requestId = const Uuid().v4();
      message = '';
      edited = true;
      candidate = '';
    });
  }

  Future<void> run(String action) async {
    if (!live) return;
    final load = action == 'load';
    final details = trial
        ? FoodTrial(
            dish.text.trim(),
            ingredients.text.trim(),
            note.text.trim(),
          ).note
        : note.text.trim();
    if (!load && trial && FoodTrial.read(details) == null) {
      setState(() => message = '请填写辅食名称、食材和一句观察');
      return;
    }
    if (!load && !trial && FoodTrial.read(details) != null) {
      setState(() => message = '请用辅食尝试填写，或去掉备注中的辅食标记');
      return;
    }
    final number = double.tryParse(amount.text.trim());
    if (!load &&
        unit == '分钟' &&
        (number == null ||
            number < 1 ||
            number > 1440 ||
            number != number.truncateToDouble())) {
      setState(() => message = '请输入 1 至 1440 的整分钟数');
      return;
    }
    if (!load &&
        (number == null || !number.isFinite || number <= 0 || number > 10000)) {
      setState(() => message = '数量须大于 0，最多 10000');
      return;
    }
    setState(() {
      watch!.invalidate();
      busy = true;
      message = '';
    });
    try {
      await widget.repo.authenticated((api, token) async {
        if (!live) return;
        if (load) {
          history = await api.feedHistory(
            FeedScope(target: widget.target),
            token,
          );
          if (!live) return;
          denied = false;
          sync();
          final draft = await widget.repo.feedingDraft(widget.target, revision);
          if (!live) return;
          restore(draft);
          return;
        }
        final body = FeedRequest(
          target: widget.target,
          occurred: occurred.toUtc().toIso8601String(),
          amount: number!,
          unit: unit,
          feeder: feeder.text.trim(),
          note: details,
          requestId: requestId,
          decision: action == 'draft' ? 'check' : action,
          candidate: candidate,
        );
        await widget.repo.feedingDraft(
          widget.target,
          revision,
          save: body,
          expectedId: draftId,
        );
        draftId = body.requestId;
        if (!live) return;
        if (action == 'draft') {
          message = '仅存本机，待联网核验';
          return;
        }
        await api.feedHistory(FeedScope(target: widget.target), token);
        if (!live) return;
        final result = await api.feedRecord(body, token);
        if (!live) return;
        history = result;
        candidate = result.conflict;
        sync();
        if (result.conflict.isNotEmpty) {
          message = '可能是同一次喂养，请核对后选择';
          return;
        }
        await widget.repo.feedingDraft(
          widget.target,
          revision,
          remove: body.requestId,
        );
        if (!live) return;
        draftId = null;
        edited = false;
        amount.clear();
        note.clear();
        dish.clear();
        ingredients.clear();
        feeder.clear();
        occurred = DateTime.now();
        requestId = const Uuid().v4();
        message = '喂养已保存';
      });
    } catch (e) {
      if (!live) return;
      if (e is ApiFailure && e.code == 'network') watch!.disconnect();
      history = null;
      query = null;
      if (e is ApiFailure &&
          ![
            'network',
            'care_time',
            'request_mismatch',
            'candidate_changed',
          ].contains(e.code)) {
        denied = true;
        amount.clear();
        feeder.clear();
        note.clear();
        dish.clear();
        ingredients.clear();
        occurred = DateTime.now();
        trial = false;
        edited = false;
        candidate = '';
        unit = '毫升';
        if (const {
          'care_unavailable',
          'care_expired',
          'care_read_only',
          'care_inactive',
        }.contains(e.code)) {
          await widget.repo.feedingDraft(
            widget.target,
            revision,
            remove: 'all',
          );
        }
      }
      message = e is ApiFailure && e.code == 'draft_changed'
          ? '已有其他草稿，请重新核权后核对'
          : e is ApiFailure && e.code == 'network'
          ? '网络不可用，请联网核权后重试'
          : e is ApiFailure && e.code == 'care_time'
          ? '请核对时间，不能晚于现在或早于授权'
          : '无法核验，请检查原授权和记录时间';
    } finally {
      if (live) setState(() => busy = false);
    }
  }

  Future<void> pick() async {
    final date = await showDatePicker(
      context: context,
      initialDate: occurred,
      firstDate: DateTime(1900),
      lastDate: DateTime.now(),
    );
    if (date == null || !mounted || !live) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(occurred),
    );
    if (time == null || !live) return;
    occurred = DateTime(
      date.year,
      date.month,
      date.day,
      time.hour,
      time.minute,
    );
    edit();
  }

  @override
  Widget build(BuildContext context) {
    if (!live) return const SizedBox.shrink();
    if (timing && history != null) {
      return Offstage(offstage: obscured, child: _MilkPanel(this));
    }
    final conflict = candidate;
    final rows = history?.items ?? <FeedEntry>[];
    bool matches(FeedEntry row) =>
        row.unit != '分钟' &&
        (actualOnly
                ? FoodTrial.read(row.note)?.ate(query ?? '')
                : FoodTrial.read(row.note)?.matches(query ?? '')) ==
            true;
    final count = FoodTrial.meals(
      rows.where(matches).map((r) => (id: r.id, mergedInto: r.mergedInto)),
    );
    return Scaffold(
      appBar: AppBar(
        leading: TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('返回'),
        ),
        title: const Text('喂养记录'),
      ),
      body: ListView(
        scrollCacheExtent: const ScrollCacheExtent.pixels(1800),
        padding: const EdgeInsets.all(16),
        children: [
          Text(widget.label),
          if (history != null)
            OutlinedButton(
              onPressed: busy ? null : () => setState(() => timing = true),
              child: const Text('亲喂和吸奶计时'),
            ),
          watch!.status(),
          if (widget.write && !denied) ...[
            if (history != null) _Recipes(this),
            if (history != null) _Packages(this),
            SwitchListTile(
              title: const Text('辅食尝试'),
              subtitle: const Text('只拍餐桌照无需登记，按实际吃下的量填写。'),
              value: trial,
              onChanged:
                  busy ||
                      draftId != null ||
                      [
                        dish,
                        ingredients,
                        note,
                        amount,
                        feeder,
                      ].any((c) => c.text.isNotEmpty)
                  ? null
                  : (value) => setState(() {
                      trial = value;
                      unit = value ? '克' : '毫升';
                    }),
            ),
            if (trial) ...[
              TextField(
                controller: dish,
                enabled: !busy,
                onChanged: edit,
                maxLength: 40,
                decoration: const InputDecoration(labelText: '辅食名称'),
              ),
              TextField(
                controller: ingredients,
                enabled: !busy,
                onChanged: edit,
                maxLength: 80,
                decoration: const InputDecoration(
                  labelText: '食材',
                  helperText: '只填实际吃下的食材，用顿号分隔',
                ),
              ),
            ],
            TextButton(
              onPressed: busy ? null : pick,
              child: Text('喂养时间 · ${occurred.toString().substring(0, 16)}'),
            ),
            TextField(
              controller: amount,
              enabled: !busy,
              onChanged: edit,
              keyboardType: TextInputType.numberWithOptions(
                decimal: unit != '分钟',
              ),
              decoration: InputDecoration(
                labelText: unit == '分钟'
                    ? '亲喂时长（分钟）'
                    : trial
                    ? '实际吃下的量'
                    : '数量',
              ),
            ),
            Wrap(
              spacing: 8,
              children: [
                for (final u in ['毫升', '克', if (!trial) '分钟'])
                  ChoiceChip(
                    label: Text(u == '分钟' ? '亲喂（分钟）' : u),
                    selected: unit == u,
                    onSelected: busy
                        ? null
                        : (_) {
                            if (unit == u) return;
                            amount.clear();
                            unit = u;
                            edit();
                          },
                  ),
              ],
            ),
            TextField(
              controller: feeder,
              enabled: !busy,
              onChanged: edit,
              maxLength: 40,
              decoration: const InputDecoration(labelText: '实际喂养人（可选）'),
            ),
            TextField(
              controller: note,
              enabled: !busy,
              onChanged: edit,
              maxLength: trial ? 150 : 300,
              decoration: InputDecoration(labelText: trial ? '一句观察' : '备注（可选）'),
            ),
            const Text(
              '确认保存即选择同步本次喂养，以登录账号署名。本家该孩子的代管人和时段内获准查看饮食的照护人可见本条及备注。暂存仅留本机，不自动提交。',
            ),
            if (conflict.isEmpty)
              FilledButton(
                onPressed: busy ? null : () => run('check'),
                child: const Text('确认保存本次喂养'),
              ),
            TextButton(
              onPressed: busy ? null : () => run('draft'),
              child: const Text('暂存喂养草稿'),
            ),
          ],
          Text(message),
          if (!busy && history == null)
            TextButton(onPressed: () => run('load'), child: const Text('重新核权')),
          if (history?.items.isEmpty == true) const Text('暂无记录'),
          if (history != null) ...[
            TextButton(
              onPressed: busy
                  ? null
                  : () => setState(() => query = query == null ? '' : null),
              child: Text(query == null ? '查辅食' : '全部喂养'),
            ),
            if (query != null) ...[
              TextField(
                decoration: const InputDecoration(labelText: '搜索辅食、食材或观察'),
                onChanged: (v) => setState(() => query = v),
              ),
              SwitchListTile(
                title: const Text('仅查实际食材全名'),
                subtitle: const Text('关闭时也搜菜名和观察，命中不代表吃过该食材。旧记录按原文保留。'),
                value: actualOnly,
                onChanged: (v) => setState(() => actualOnly = v),
              ),
              Text('匹配的辅食进食次数 · $count（同一次合并后只计一次）'),
            ],
          ],
          for (final r in rows.where(
            (r) => query == null || matches(r) || r.id == conflict,
          )) ...[
            ListTile(
              title: Text(
                '${r.mergedInto.isEmpty ? "" : "合并来源 · "}${r.unit == '分钟' ? '亲喂 · ${r.amount.toInt()}' : r.amount} ${r.unit} · ${DateTime.parse(r.occurred).toLocal()}',
              ),
              subtitle: Text(
                '记录人 · ${r.author}\n实际喂养人 · ${r.feeder.isEmpty ? "未填" : r.feeder}\n备注 · ${r.note}\n记录时间 · ${DateTime.parse(r.recorded).toLocal()}',
              ),
            ),
            if (r.id == conflict)
              Wrap(
                children: [
                  TextButton(
                    onPressed: busy ? null : () => run('merge'),
                    child: const Text('合并到这次并保留署名'),
                  ),
                  TextButton(
                    onPressed: busy ? null : () => run('keep'),
                    child: const Text('分别保留'),
                  ),
                ],
              ),
          ],
        ],
      ),
    );
  }
}

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../api/client.g.dart';
import 'identity/data/identity_repository.dart';
import 'task_week.dart';

class PickupLink extends StatelessWidget {
  const PickupLink(this.repo, this.owner, {super.key});
  final IdentityRepository repo;
  final String owner;
  @override
  Widget build(BuildContext context) => ListTile(
    leading: const Icon(Icons.directions_walk),
    title: const Text('安排接送'),
    subtitle: const Text('查看本次邀请或更换接送人'),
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
  List<PickupView> rows = [];
  List<CareOption> options = [];
  final place = TextEditingController();
  String child = '', recipient = '', message = '正在核对…';
  DateTime date = DateTime.now().add(const Duration(days: 1));
  String request = const Uuid().v4();
  int epoch = 0;
  bool writing = false;
  bool busy = false, visible = true, ended = false;
  late final Timer timer;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(end);
    sync();
    timer = Timer.periodic(const Duration(seconds: 3), (_) {
      if (!busy && visible && !ended) sync();
    });
  }

  void end() {
    ended = true;
    place.clear();
    clear();
  }

  void clear() {
    epoch++;
    setState(() {
      rows = [];
      options = [];
      busy = false;
      message = ended ? '账号已变化，请返回' : '等待联网核对';
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    visible = state == AppLifecycleState.resumed;
    clear();
    if (visible && !ended) sync();
  }

  @override
  void dispose() {
    timer.cancel();
    IdentityRepository.sessionRevision.removeListener(end);
    WidgetsBinding.instance.removeObserver(this);
    place.dispose();
    super.dispose();
  }

  Future<void> sync([PickupRequest? change]) async {
    if ((busy && (change == null || writing)) || ended || !visible) return;
    writing = change != null;
    final id = ++epoch;
    busy = true;
    final session = IdentityRepository.sessionRevision.value;
    bool valid() =>
        mounted &&
        visible &&
        !ended &&
        epoch == id &&
        session == IdentityRepository.sessionRevision.value;
    try {
      final result = await widget.repo
          .authenticatedOwner(widget.owner, (api, t) async {
            final opts = await api.careOptions(t);
            if (!valid()) throw StateError('页面已失效');
            if (change != null &&
                (await widget.repo.diaryOwner() != widget.owner || !valid())) {
              throw StateError('账号已变化');
            }
            final list = change == null
                ? await api.pickups(t)
                : await api.changePickup(change, t);
            return (opts.items, list.items);
          })
          .timeout(const Duration(seconds: 4));
      if (!mounted || id != epoch) return;
      setState(() {
        options = result.$1;
        rows = result.$2;
        message = '';
        if (rows.any((r) => r.requestId == request && r.side == 'owner')) {
          place.clear();
          request = const Uuid().v4();
          child = recipient = '';
        }
      });
    } catch (_) {
      if (mounted && id == epoch) {
        setState(() {
          rows = [];
          options = [];
          message = '无法核对或安排已变化，请联网刷新';
        });
      }
    } finally {
      if (id == epoch) {
        // timeout 不会取消底层候选人请求，禁止迟到的回调继续发送。
        epoch++;
        busy = false;
      }
    }
  }

  Future<void> choose() async {
    final day = await pickRecordDate(context, date, firstDate: DateTime.now());
    if (day == null || !mounted) return;
    final time = await pickRecordTime(context, TimeOfDay.fromDateTime(date));
    if (time != null && mounted) {
      setState(() {
        date = DateTime(day.year, day.month, day.day, time.hour, time.minute);
        request = const Uuid().v4();
      });
    }
  }

  String stamp(DateTime t) =>
      t.toLocal().toIso8601String().substring(0, 16).replaceFirst('T', ' ');
  Widget action(
    PickupView row,
    String label,
    String verb, [
    String target = '',
  ]) => TextButton(
    onPressed: () => sync(
      PickupRequest(
        requestId: row.requestId,
        revision: row.revision,
        action: verb,
        familyId: row.familyId,
        childRef: row.childRef,
        recipientRef: target,
      ),
    ),
    child: Text(label),
  );
  Widget card(PickupView row) => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${row.child} · ${stamp(DateTime.parse(row.at))}',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          Text(row.status),
          if (row.confirmedAt.isNotEmpty) ...[
            Text(
              '${row.side == "owner" ? row.confirmedBy : "你"} 于 ${stamp(DateTime.parse(row.confirmedAt))} 确认',
            ),
            const Text('仅供家人核对，不作入园凭证或出席记录。'),
          ] else if (row.side == 'active') ...[
            const Text('请在实际接到孩子后确认。确认后不能撤销或换人。'),
            action(row, '确认已接到孩子', 'confirm'),
          ],
          if (row.side != 'owner')
            Text(
              '地点仅在接受后可见，最晚至 ${stamp(DateTime.parse(row.at).add(const Duration(hours: 2)))}。',
            ),

          if (row.place.isNotEmpty) Text(row.place),
          if (row.side == 'pending') ...[
            const Text('请在接送时间前答复。'),
            Wrap(
              children: [
                action(row, '接受安排', 'accept'),
                action(row, '拒绝', 'reject'),
              ],
            ),
          ],
          if (row.side == 'owner' && row.confirmedAt.isEmpty) ...[
            if (row.active.isNotEmpty) Text('当前接送人 · ${row.active}'),
            if (row.pending.isNotEmpty) Text('等待 ${row.pending} 接受'),
            const Text('换人后，等新接送人接受才切换。撤销将同时取消邀请。'),
            Wrap(
              children: [
                for (final opt in options.where(
                  (o) =>
                      o.childRef == row.childRef && o.familyId == row.familyId,
                ))
                  for (final r in opt.recipients)
                    if (!row.closed &&
                        r.memberRef != row.activeRef &&
                        r.memberRef != row.pendingRef)
                      action(
                        row,
                        '邀请 ${r.nickname}（${r.yangyangId}）',
                        'invite',
                        r.memberRef,
                      ),
                if (row.active.isNotEmpty || row.pending.isNotEmpty)
                  action(row, '撤销本次安排', 'revoke'),
              ],
            ),
          ],
        ],
      ),
    ),
  );
  @override
  Widget build(BuildContext context) {
    final selected = options.where((o) => o.childRef == child).firstOrNull;
    return Scaffold(
      appBar: AppBar(
        title: const Text('安排接送'),
        actions: [
          IconButton(
            onPressed: () => sync(),
            icon: const Icon(Icons.refresh),
            tooltip: '刷新接送',
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              '仅限本次接送。接受不代表已接到孩子，不改变照护或相册权限。到点邀请失效，接送人最晚可查看至约定时间后两小时。',
            ),
            if (message.isNotEmpty) Text(message),
            if (message.isEmpty && rows.isEmpty) const Text('暂无接送安排'),
            for (final r in rows) card(r),
            if (options.isNotEmpty) ...[
              const Divider(),
              Text('新安排', style: Theme.of(context).textTheme.titleLarge),
              Wrap(
                children: [
                  for (final o in options)
                    ChoiceChip(
                      label: Text(
                        '${o.familyName} · ${o.childName}（${o.childNumber}）',
                      ),
                      selected: child == o.childRef,
                      onSelected: (_) => setState(() {
                        child = o.childRef;
                        recipient = '';
                        request = const Uuid().v4();
                      }),
                    ),
                ],
              ),
              if (selected != null) ...[
                TextButton(
                  onPressed: choose,
                  child: Text('接送时间 · ${stamp(date)}'),
                ),
                TextField(
                  controller: place,
                  maxLength: 100,
                  autocorrect: false,
                  enableSuggestions: false,
                  onChanged: (_) => setState(() {
                    request = const Uuid().v4();
                  }),
                  decoration: const InputDecoration(labelText: '接送地点（接受后可见）'),
                ),
                Wrap(
                  children: [
                    for (final r in selected.recipients)
                      ChoiceChip(
                        label: Text('${r.nickname}（${r.yangyangId}）'),
                        selected: recipient == r.memberRef,
                        onSelected: (_) => setState(() {
                          recipient = r.memberRef;
                          request = const Uuid().v4();
                        }),
                      ),
                  ],
                ),
                FilledButton(
                  onPressed:
                      place.text.trim().isEmpty ||
                          !date.isAfter(DateTime.now()) ||
                          !selected.recipients.any(
                            (r) => r.memberRef == recipient,
                          )
                      ? null
                      : () => sync(
                          PickupRequest(
                            requestId: request,
                            familyId: selected.familyId,
                            childRef: child,
                            recipientRef: recipient,
                            at: date.toUtc().toIso8601String(),
                            place: place.text.trim(),
                          ),
                        ),
                  child: const Text('发出本次邀请'),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

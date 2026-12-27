import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../api/client.g.dart';
import 'identity/data/identity_repository.dart';

class FamilyPermissions extends StatefulWidget {
  const FamilyPermissions(this.repo, this.owner, {super.key});
  final IdentityRepository repo;
  final String owner;
  @override
  State<FamilyPermissions> createState() => _State();
}

class _State extends State<FamilyPermissions> with WidgetsBindingObserver {
  final session = IdentityRepository.sessionRevision.value;
  PermissionList? board;
  String? family;
  String message = '';
  int epoch = 0;
  bool foreground = true, busy = false;
  Timer? timer;
  PermissionAction? preview;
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
    setState(() {
      board = null;
      preview = null;
      family = null;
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
    super.dispose();
  }

  Future<void> load({PermissionAction? action, bool poll = false}) async {
    if (!foreground ||
        busy ||
        session != IdentityRepository.sessionRevision.value) {
      return;
    }
    timer?.cancel();
    final id = ++epoch;
    final single = board?.items
        .where((x) => x.token == action?.token && isSingle(x))
        .firstOrNull;
    final stopping =
        action != null &&
        (board?.items.any((x) => x.token == action.token && x.share) ?? false);
    if (!poll) {
      setState(() {
        busy = true;
        board = null;
        preview = null;
        message = '';
      });
    }
    try {
      final next = await widget.repo
          .authenticatedOwner(widget.owner, (api, t) async {
            if (single != null) {
              await api.changeAssistance(
                SingleHelpAction(
                  token: single.token,
                  revision: single.revision,
                  operation: !single.mine
                      ? 'record'
                      : single.saved
                      ? 'revoke'
                      : 'grant',
                ),
                t,
              );
            } else if (action != null) {
              await api.reviewPermission(action, t);
            }
            return api.assistanceBoard(t);
          })
          .timeout(const Duration(seconds: 8));
      if (!mounted || id != epoch) return;
      setState(() {
        board = next;
        busy = false;
        if (!next.items.any((x) => x.token == preview?.token)) preview = null;
        if (!next.items.any((x) => x.family == family)) family = null;
        if (action != null) {
          message = single != null
              ? '已提交，请核对当前协助和代记次数'
              : !stopping
              ? '已记录选择，原有权限不变'
              : '已停止分享，原记录仍保留';
        }
      });
      timer = Timer(const Duration(seconds: 5), () => load(poll: true));
    } catch (_) {
      if (!mounted || id != epoch) return;
      clear();
      message = '暂时无法核对，请联网刷新确认结果';
    }
  }

  bool isSingle(PermissionItem x) => x.kind.startsWith('单项协助 · ');

  Widget singleHelp(PermissionItem x) {
    final verb = !x.mine
        ? '代记一次'
        : x.saved
        ? '撤回协助'
        : '选择这项帮助';
    final reviewing = preview?.token == x.token;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(x.saved ? '协助中' : '未授权'),
        if (reviewing)
          Text(
            !x.mine
                ? '将以你的署名记录一次，不能修改原记录。'
                : x.saved
                ? '撤回后立即停止代记，已有署名和记录保留。'
                : '只授权这位家人在本家代记这一项。将替换你在所有家庭中的上一项协助，旧照护和分享不会恢复。',
          ),
        Wrap(
          children: [
            TextButton(
              onPressed: () {
                if (reviewing) {
                  load(action: preview);
                  return;
                }
                setState(
                  () => preview = PermissionAction(
                    token: x.token,
                    revision: x.revision,
                    adjust: !x.mine || !x.saved,
                  ),
                );
              },
              child: Text(reviewing ? '确认$verb' : verb),
            ),
            if (reviewing)
              TextButton(
                onPressed: () => setState(() => preview = null),
                child: const Text('取消'),
              ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final rows = board?.items ?? <PermissionItem>[];
    final homes = {for (final row in rows) row.family: row.home};
    return Scaffold(
      appBar: AppBar(title: const Text('核对家人仍能做的事')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (rows.any(isSingle))
              const Text('独立管理后可重选一位家人的一项帮助。请选择家庭，再核对姓名、秧秧 ID 和事项。')
            else
              const Text('保留协助或提出调整后，对应家长可以核对你的选择。代管不会自动改变。'),
            TextButton(
              onPressed: busy ? null : () => load(),
              child: const Text('重新核对'),
            ),
            if (busy) const LinearProgressIndicator(),
            if (message.isNotEmpty) Text(message),
            if (board != null) ...[
              if (!rows.any((x) => x.family == family && x.kind == '家人照护') &&
                  family != null)
                const Text('本家暂无照护授权记录'),
              if (rows.isEmpty ||
                  (family != null &&
                      !rows.any((x) => x.family == family && x.kind != '家人照护')))
                const Text('暂无有效协助、主动分享或待核对的选择'),
              for (final h in homes.entries)
                ChoiceChip(
                  label: Text(
                    homes.values.where((v) => v == h.value).length > 1
                        ? '核对 · ${h.value} · ${h.key.substring(0, 8)}'
                        : '核对 · ${h.value}',
                  ),
                  selected: family == h.key,
                  onSelected: (_) {
                    setState(() {
                      family = h.key;
                      preview = null;
                    });
                    load();
                  },
                ),
              if (family == null && homes.isNotEmpty) const Text('请选择要核对的家庭'),
              for (final x in rows.where((x) => x.family == family))
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${x.kind} · ${x.name}',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        Text('${x.home} · ${x.scope}'),
                        Text('核对编号 ${x.token.substring(0, 8)}'),
                        if (isSingle(x))
                          singleHelp(x)
                        else ...[
                          if (x.saved) Text(x.adjust ? '已提出调整' : '已保留协助'),
                          if (x.mine)
                            if (preview?.token == x.token) ...[
                              Text(
                                x.share
                                    ? '停止后对方不能再打开，已看到的内容无法追回。'
                                    : '仅请这位家长复核协助范围，现有代管不变。',
                              ),
                              TextButton(
                                onPressed: () => load(action: preview),
                                child: Text(x.share ? '确认停止分享' : '确认提出调整'),
                              ),
                              TextButton(
                                onPressed: () => setState(() => preview = null),
                                child: const Text('取消'),
                              ),
                            ] else
                              Wrap(
                                children: [
                                  if (!x.share)
                                    TextButton(
                                      onPressed: () => load(
                                        action: PermissionAction(
                                          token: x.token,
                                          revision: x.revision,
                                          adjust: false,
                                        ),
                                      ),
                                      child: const Text('保留协助'),
                                    ),
                                  TextButton(
                                    onPressed: () => setState(
                                      () => preview = PermissionAction(
                                        token: x.token,
                                        revision: x.revision,
                                        adjust: true,
                                      ),
                                    ),
                                    child: Text(x.share ? '停止分享' : '提出调整'),
                                  ),
                                ],
                              ),
                        ],
                      ],
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

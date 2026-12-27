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
            if (action != null) await api.reviewPermission(action, t);
            return api.familyPermissions(t);
          })
          .timeout(const Duration(seconds: 8));
      if (!mounted || id != epoch) return;
      setState(() {
        board = next;
        busy = false;
        if (!next.items.any((x) => x.token == preview?.token)) preview = null;
        if (!next.items.any((x) => x.family == family)) family = null;
        if (action != null) {
          message = !stopping ? '已记录选择，原有权限不变' : '已停止分享，原记录仍保留';
        }
      });
      timer = Timer(const Duration(seconds: 5), () => load(poll: true));
    } catch (_) {
      if (!mounted || id != epoch) return;
      clear();
      message = '暂时无法核对，请联网刷新确认结果';
    }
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

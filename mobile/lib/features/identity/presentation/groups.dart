import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../data/identity_repository.dart';

class GroupsPage extends StatefulWidget {
  const GroupsPage(this.owner, this.repo, {super.key});
  final String owner;
  final IdentityRepository repo;
  @override
  State<GroupsPage> createState() => _GroupsState();
}

class _GroupsState extends State<GroupsPage> with WidgetsBindingObserver {
  final revision = IdentityRepository.sessionRevision.value;
  CircleBoard? board;
  bool busy = false, foreground = true;
  int epoch = 0;
  late final Timer timer;
  bool get active =>
      mounted &&
      foreground &&
      revision == IdentityRepository.sessionRevision.value;
  @override
  void initState() {
    super.initState();
    IdentityRepository.sessionRevision.addListener(clear);
    WidgetsBinding.instance.addObserver(this);
    timer = Timer.periodic(const Duration(seconds: 4), (_) {
      if (board != null && !busy) load(quiet: true);
    });
    load();
  }

  int lifetime = 0;
  DialogRoute<bool>? confirmation;
  void clear() {
    lifetime++;
    final old = confirmation;
    confirmation = null;
    if (old != null && old.isActive) old.navigator?.removeRoute(old);
    epoch++;
    setState(() {
      board = null;
      busy = false;
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    clear();
    if (active) load();
  }

  @override
  void dispose() {
    timer.cancel();
    IdentityRepository.sessionRevision.removeListener(clear);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> load({InterestChoice? choice, bool quiet = false}) async {
    if (!active || busy) return;
    final id = ++epoch;
    if (!quiet) {
      setState(() {
        board = null;
        busy = true;
      });
    }
    final command = choice == null
        ? const InterestCommand(action: '查看')
        : InterestCommand.fromJson(choice.toJson());
    CircleBoard? next;
    try {
      next = await widget.repo
          .authenticatedOwner(
            widget.owner,
            (api, token) => api.interestGroups(command, token),
          )
          .timeout(const Duration(seconds: 10));
    } catch (_) {
      next = null;
    }
    if (active && id == epoch) {
      setState(() {
        board = next;
        busy = false;
      });
    }
  }

  Future<void> choose(InterestChoice choice) async {
    final action = choice.action;
    if (['退出小组', '删除', '撤回'].contains(action)) {
      final scope = lifetime;
      final dialog = DialogRoute<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text('$action · ${choice.group}'),
          content: Text(
            action == '退出小组'
                ? '旧入口和邀请失效，本人话题撤回。组长或最后一位审核员退出会封存全组，家庭权限不变。'
                : '组内将不再展示该话题，置顶同步取消。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () {
                if (scope == lifetime && active && c.mounted) {
                  Navigator.pop(c, true);
                }
              },
              child: Text('确认$action'),
            ),
          ],
        ),
      );
      confirmation = dialog;
      final ok = await Navigator.of(context).push(dialog);
      if (identical(confirmation, dialog)) confirmation = null;
      if (scope != lifetime || !active || ok != true) return;
    }
    await load(choice: choice);
  }

  @override
  Widget build(BuildContext context) {
    final data = board;
    return Scaffold(
      appBar: AppBar(title: const Text('兴趣小组')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('封闭演练 · 仅用社区身份，不共享家庭资料。邀请只留在本房间。'),
            const Divider(),
            if (!active)
              const Text('请重新进入')
            else if (busy)
              const LinearProgressIndicator()
            else if (data == null) ...[
              const Text('状态未确认，请先核对最新结果。'),
              TextButton(onPressed: () => load(), child: const Text('重新核对')),
            ] else ...[
              Text(
                data.summary,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              for (final name
                  in data.options.map((e) => e.request.group).toSet())
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          name,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        for (final topic
                            in data.options
                                .where((e) => e.request.group == name)
                                .map((e) => e.request.topic)
                                .toSet()) ...[
                          if (topic.isNotEmpty) Text(topic),
                          Wrap(
                            spacing: 6,
                            children: [
                              for (final item in data.options.where(
                                (e) =>
                                    e.request.group == name &&
                                    e.request.topic == topic,
                              ))
                                TextButton(
                                  key: ValueKey('$name/${item.label}/$topic'),
                                  onPressed: () => choose(item.request),
                                  child: Text(item.label),
                                ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              TextButton(onPressed: () => load(), child: const Text('重新核对')),
            ],
          ],
        ),
      ),
    );
  }
}

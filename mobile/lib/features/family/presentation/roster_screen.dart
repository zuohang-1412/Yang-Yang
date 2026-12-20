import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../../../api/transport.dart';
import '../../identity/data/identity_repository.dart';
import 'elder_invitation_screen.dart';

class RosterScreen extends ConsumerStatefulWidget {
  const RosterScreen({super.key});
  @override
  ConsumerState<RosterScreen> createState() => _RosterState();
}

class _RosterState extends ConsumerState<RosterScreen> {
  List<Roster> homes = [];
  bool busy = false;
  String? error;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load([RosterChange? change]) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
      homes = [];
    });
    try {
      final result = await ref
          .read(identityProvider)
          .authenticated(
            (api, token) => change == null
                ? api.myRosters(token)
                : api.changeRoster(change, token),
          );
      if (mounted) setState(() => homes = result.items);
    } on ApiFailure {
      if (mounted) setState(() => error = '未能确认最新名单或权限，请刷新后核对。');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget action(Roster h, RosterPerson p, String code, String label) =>
      TextButton(
        onPressed: () async {
          final confirmed = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: Text('$label · ${p.name}'),
              content: Text(switch (code) {
                'assign' => '对方可邀请长辈、移除符合条件的成员。你此前的委托及其待确认邀请将失效。',
                'cancel' => '对方将失去名单权限，发出的待确认邀请也将失效。',
                _ => '将从「${h.name}」移除这位长辈及其在本家的长辈关系，重新加入需要再次确认。',
              }),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('返回'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('确认'),
                ),
              ],
            ),
          );
          if (confirmed == true && mounted) {
            await load(
              RosterChange(
                familyId: h.familyId,
                rosterVersion: h.rosterVersion,
                action: code,
                target: p.ref,
              ),
            );
          }
        },
        child: Text(label),
      );

  @override
  Widget build(BuildContext context) {
    ref.watch(identityProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('家庭管理员'),
        actions: [
          IconButton(
            onPressed: busy ? null : () => load(),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            if (busy)
              const LinearProgressIndicator()
            else if (homes.isEmpty)
              Text(error ?? '目前没有可管理的家庭。'),
            for (final h in homes) ...[
              Text(
                '${h.name} · ${h.familyId.substring(0, 6)}',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              Text(h.founder ? '每位建家人可委托一位已加入的成年人。' : '你受托管理本家名单。'),
              const Text('名单权限不含儿童代管或账本权限。仅可移除没有照护记录、未受托的普通长辈。'),
              for (final p in h.people)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Divider(),
                    Text(
                      '${p.name} · ${p.ref.substring(0, 6)}${p.mine ? " · 我委托的管理员" : ""}',
                    ),
                    Wrap(
                      children: [
                        if (p.candidate) action(h, p, 'assign', '指定管理员'),
                        if (p.mine) action(h, p, 'cancel', '取消委托'),
                        if (p.removable) action(h, p, 'remove', '移除成员'),
                        if (p.child)
                          TextButton(
                            onPressed: () async {
                              await Navigator.of(context).push(
                                MaterialPageRoute<bool>(
                                  builder: (_) =>
                                      ElderInvitationScreen.delegated(
                                        roster: h,
                                        person: p,
                                      ),
                                ),
                              );
                              if (mounted) await load();
                            },
                            child: const Text('邀请长辈'),
                          ),
                      ],
                    ),
                  ],
                ),
            ],
          ],
        ),
      ),
    );
  }
}

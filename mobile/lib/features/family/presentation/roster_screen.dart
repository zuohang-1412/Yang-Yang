import 'package:yangyang/app/design.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';

import '../../identity/data/identity_repository.dart';
import 'content_screen.dart';
import 'elder_invitation_screen.dart';

class RosterScreen extends ConsumerStatefulWidget {
  const RosterScreen({super.key});
  @override
  ConsumerState<RosterScreen> createState() => _RosterState();
}

class _RosterState extends ConsumerState<RosterScreen> {
  List<Departure> exits = [];
  static const impact =
      '本家名单、照护、亲属关联及相关待确认邀请将失效。账号、其他家庭和历史署名保留。重新加入需新邀请，旧授权不恢复。停止使用本家共享空间，保留个人 5 GB。请先迁出个人文件，已另存副本无法收回。本地模拟未接入云文件。';
  List<Roster> homes = [];
  bool busy = false;
  String? error;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load([RosterChange? change, FamilyRename? rename]) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
      homes = [];
      exits = [];
    });
    try {
      final result = await ref
          .read(identityProvider)
          .authenticated(
            (api, token) => rename != null
                ? api.renameFamily(rename, token)
                : change == null
                ? api.myRosters(token)
                : api.changeRoster(change, token),
          );
      final mine = await ref
          .read(identityProvider)
          .authenticated((api, token) => api.myDepartures(token));
      if (mounted) {
        setState(() {
          homes = result.items;
          exits = mine.items;
        });
      }
    } catch (_) {
      if (mounted) setState(() => error = '未能确认名称、名单或权限，请刷新后核对。');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> renameHome(Roster h) async {
    var value = h.name;
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          scrollable: true,
          title: Text('修改「${h.name} · ${h.familyId.substring(0, 6)}」'),
          content: TextFormField(
            initialValue: h.name,
            autofocus: true,
            maxLength: 32,
            decoration: const InputDecoration(
              labelText: '小家名称',
              helperText: '所有成员可见',
            ),
            onChanged: (v) => update(() => value = v.trim()),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed:
                  value.isEmpty || value == h.name || value.runes.length > 32
                  ? null
                  : () => Navigator.pop(ctx, value),
              child: const Text('保存名称'),
            ),
          ],
        ),
      ),
    );
    if (mounted && name != null) {
      await load(
        null,
        FamilyRename(
          familyId: h.familyId,
          rosterVersion: h.rosterVersion,
          previousName: h.name,
          name: name,
        ),
      );
    }
  }

  Widget action(
    Roster h,
    RosterPerson p,
    String code,
    String label,
  ) => TextButton(
    onPressed: () async {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          title: Text('$label · ${p.name} · ${p.ref.substring(0, 6)}'),
          content: Text(switch (code) {
            'assign' => '对方可邀请长辈、移除符合条件的成员。你此前的委托及其待确认邀请将失效。',
            'allow_name' =>
              '允许对方修改「${h.name} · ${h.familyId.substring(0, 6)}」的名称，所有成员可见。',
            'deny_name' => '撤销对方在「${h.name}」的更名权，保留名单权限。',
            'cancel' => '对方将失去名单和更名权限，发出的待确认邀请也将失效。',
            _ =>
              '从「${h.name} · ${h.familyId.substring(0, 6)}」移除该成员。已核对无本家代管。$impact',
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
            const Landscape(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Mark(Icons.groups_outlined),
                  SizedBox(height: 16),
                  Text('家庭成员', style: Leaf.title),
                ],
              ),
            ),
            const SizedBox(height: 14),
            OutlinedButton.icon(
              icon: const Icon(Icons.lock_outline),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const ContentScreen()),
              ),
              label: const Text("内容权限"),
            ),
            const SizedBox(height: 16),
            if (busy)
              const LinearProgressIndicator()
            else if (exits.isEmpty && homes.isEmpty)
              Text(error ?? '目前没有可管理或退出的家庭。'),
            for (final d in exits) ...[
              Section('我的家庭 · ${d.name} · ${d.familyId.substring(0, 6)}'),
              if (d.block.isNotEmpty)
                Text(d.block)
              else
                OutlinedButton(
                  onPressed: () async {
                    final yes = await showDialog<bool>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        scrollable: true,
                        title: Text(
                          '退出「${d.name} · ${d.familyId.substring(0, 6)}」？',
                        ),
                        content: const Text('已核对无本家代管。$impact'),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(ctx, false),
                            child: const Text('返回'),
                          ),
                          FilledButton(
                            onPressed: () => Navigator.pop(ctx, true),
                            child: const Text('确认退出'),
                          ),
                        ],
                      ),
                    );
                    if (yes == true && mounted) {
                      await load(
                        RosterChange(
                          familyId: d.familyId,
                          rosterVersion: d.rosterVersion,
                          action: 'leave',
                          target: d.target,
                        ),
                      );
                    }
                  },
                  child: const Text('退出家庭'),
                ),
              const Divider(),
            ],
            for (final h in homes) ...[
              Text(
                '${h.name} · ${h.familyId.substring(0, 6)}',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              if (h.canRename)
                TextButton(
                  onPressed: () => renameHome(h),
                  child: const Text('修改小家名称'),
                ),
              Text(h.founder ? '每位建家人可委托一位已加入的成年人。' : '你受托管理本家名单。'),
              const Text('名单权限不含儿童代管或账本权限。仅可移除无代管、未受托的普通长辈。'),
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
                        if (p.mine)
                          action(
                            h,
                            p,
                            h.grantsName ? 'deny_name' : 'allow_name',
                            h.grantsName ? '撤销更名权' : '授权更名',
                          ),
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

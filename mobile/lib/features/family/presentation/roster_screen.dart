import 'package:yangyang/app/design.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';

import '../../identity/data/identity_repository.dart';
import 'invitation_widgets.dart';
import 'elder_invitation_screen.dart';

class RosterScreen extends ConsumerStatefulWidget {
  const RosterScreen({super.key, this.familyId});
  final String? familyId;
  @override
  ConsumerState<RosterScreen> createState() => _RosterState();
}

class _RosterState extends ConsumerState<RosterScreen> {
  List<Departure> exits = [];
  String _short(String id) => id.substring(0, id.length.clamp(0, 6));
  static const impact =
      '本家名单、照护、亲属关联及相关待确认邀请将失效。账号、其他家庭和历史署名保留。重新加入需新邀请，旧授权不恢复。停止使用本家共享空间，保留个人 5 GB。移除不会代为读取或迁移对方文件，已另存副本无法收回。';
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
          homes = result.items
              .where(
                (h) => widget.familyId == null || h.familyId == widget.familyId,
              )
              .toList();
          exits = mine.items
              .where(
                (h) => widget.familyId == null || h.familyId == widget.familyId,
              )
              .toList();
        });
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => error = change?.action == 'leave'
              ? '退出结果待核对，请刷新家庭名单。若仍在家中，请重新预览并迁移。'
              : '未能确认名称、名单或权限，请刷新后核对。',
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> copies() async {
    final revision = IdentityRepository.sessionRevision.value;
    try {
      final rows = await ref.read(identityProvider).exitCopies();
      if (!mounted || revision != IdentityRepository.sessionRevision.value) {
        return;
      }
      await showDialog<void>(
        context: context,
        builder: (c) => ValueListenableBuilder(
          valueListenable: IdentityRepository.sessionRevision,
          builder: (context, value, _) => value != revision
              ? const SizedBox.shrink()
              : AlertDialog(
                  title: const Text('本机副本 · 已校验'),
                  scrollable: true,
                  content: Column(
                    children: [
                      if (rows.isEmpty) const Text('本账号暂无本机副本'),
                      for (final row in rows.entries)
                        ExpansionTile(
                          title: Text(row.key),
                          children: [SelectableText(row.value)],
                        ),
                    ],
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(c),
                      child: const Text('关闭'),
                    ),
                  ],
                ),
        ),
      );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('本机副本无法读取或校验失败')));
      }
    }
  }

  Future<void> renameHome(Roster h) async {
    var value = h.name;
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          scrollable: true,
          title: Text('修改「${h.name} · ${_short(h.familyId)}」'),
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

  Widget action(Roster h, RosterPerson p, String code, String label) =>
      TextButton(
        onPressed: () async {
          final confirmed = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              scrollable: true,
              title: Text('$label · ${p.name} · ${_short(p.ref)}'),
              content: Text(switch (code) {
                'assign' => '对方可邀请长辈、移除符合条件的成员。你此前的委托及其待确认邀请将失效。',
                'allow_name' =>
                  '允许对方修改「${h.name} · ${_short(h.familyId)}」的名称，所有成员可见。',
                'deny_name' => '撤销对方在「${h.name}」的更名权，保留名单权限。',
                'cancel' => '对方将失去名单和更名权限，发出的待确认邀请也将失效。',
                _ =>
                  '从「${h.name} · ${_short(h.familyId)}」移除该成员。已核对无本家代管。$impact',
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
        title: const Text('家庭管理'),
        actions: [
          IconButton(
            tooltip: '刷新家庭名单',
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
            OutlinedButton(onPressed: copies, child: const Text('查看本人退家副本')),
            if (busy)
              const LinearProgressIndicator()
            else if (exits.isEmpty && homes.isEmpty)
              Text(error ?? '目前没有可管理或退出的家庭。'),
            for (final d in exits) ...[
              Section('我的家庭 · ${d.name} · ${_short(d.familyId)}'),
              if (d.block.isNotEmpty)
                Text(
                  d.block.contains('解除情侣关系')
                      ? '你们仍是伴侣。先在家人页解除伴侣关系，双方仍留在家中。如需离开，再单独确认退出。'
                      : d.block == '本家需保留一位建家人。'
                      ? '你是最后一位建家人，不能退出这个家。'
                      : d.block,
                )
              else
                OutlinedButton(
                  onPressed: () async {
                    final repo = ref.read(identityProvider);
                    final revision = IdentityRepository.sessionRevision.value;
                    late ExitPlan plan;
                    try {
                      plan = await repo.authenticated(
                        (a, t) => a.previewExit(
                          RosterChange(
                            familyId: d.familyId,
                            rosterVersion: d.rosterVersion,
                            action: 'leave',
                            target: d.target,
                          ),
                          t,
                        ),
                      );
                    } catch (_) {
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('无法核对，请在可信设备刷新重试')),
                        );
                      }
                      return;
                    }
                    if (!context.mounted ||
                        revision != IdentityRepository.sessionRevision.value) {
                      return;
                    }
                    Widget guarded(Widget child) => ValueListenableBuilder(
                      valueListenable: IdentityRepository.sessionRevision,
                      builder: (_, value, _) => value == revision && mounted
                          ? child
                          : const SizedBox.shrink(),
                    );
                    final proceed = await Navigator.push<bool>(
                      context,
                      MaterialPageRoute(
                        builder: (c) => guarded(
                          Scaffold(
                            appBar: AppBar(title: const Text('退出前请核对')),
                            body: SafeArea(
                              child: ListView(
                                padding: const EdgeInsets.all(20),
                                children: [
                                  Text('退出「${d.name}」', style: Leaf.title),
                                  const SizedBox(height: 16),
                                  const Facts([
                                    (
                                      Icons.home_outlined,
                                      '只有你离开',
                                      '小家会保留，其他家人仍是成员。',
                                    ),
                                    (
                                      Icons.key_outlined,
                                      '本家权限和相关邀请失效',
                                      '你的本家名单、照护、亲属关联及相关待确认邀请失效。重新加入需要新邀请，旧授权不会恢复。',
                                    ),
                                    (
                                      Icons.archive_outlined,
                                      '保留个人资料和历史署名',
                                      '账号、其他家庭和个人 5 GB 不受影响。退出后无法使用本家共享空间。退出共享仅停用额度。退家不会退订本人套餐，已另存的副本无法收回。',
                                    ),
                                  ]),
                                  Text(
                                    '本人文件 ${plan.files.length} 份 · ${plan.used} 字节。模拟额度 ${plan.before} → ${plan.after} 字节（1000 字节代表 1 GB），预计超额 ${(plan.used - plan.after).clamp(0, plan.used)} 字节。',
                                  ),
                                  if (plan.handover)
                                    const Text('未生效的本家付费交接失效，已生效责任保留至本期末。'),
                                  for (final f in plan.files)
                                    Text(
                                      '样本 #${f.sample} · ${f.checksum.substring(0, 12)}',
                                    ),
                                  const Text(
                                    '仅迁出本人模拟文件至本机安全存储并读回校验。保留原件，返回也保留已写副本。同机副本不算异机备份。',
                                  ),
                                  const SizedBox(height: 20),
                                  FilledButton(
                                    onPressed: () => Navigator.pop(c, true),
                                    style: FilledButton.styleFrom(
                                      backgroundColor: Leaf.clay,
                                    ),
                                    child: const Text('迁移并核对'),
                                  ),
                                  TextButton(
                                    onPressed: () => Navigator.pop(c),
                                    child: const Text('暂不退出'),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                    if (!context.mounted || proceed != true) return;
                    late int proof;
                    try {
                      proof = await repo.migrateForExit(plan, revision);
                    } catch (_) {
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('迁移未完成，未退出。请重新预览重试。')),
                        );
                      }
                      return;
                    }
                    if (!context.mounted ||
                        revision != IdentityRepository.sessionRevision.value) {
                      return;
                    }
                    final yes = await showDialog<bool>(
                      context: context,
                      builder: (ctx) => guarded(
                        AlertDialog(
                          scrollable: true,
                          title: Text('退出「${d.name} · ${_short(d.familyId)}」？'),
                          content: Text(
                            '已读回核对 ${plan.files.length} 份本人文件。已核对无本家代管。只有你退出，小家和其他成员都会保留。重新加入需要新的邀请。',
                          ),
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
                      ),
                    );
                    if (yes == true &&
                        mounted &&
                        revision == IdentityRepository.sessionRevision.value) {
                      await load(
                        RosterChange(
                          familyId: d.familyId,
                          rosterVersion: d.rosterVersion,
                          action: 'leave',
                          proof: proof,
                          target: d.target,
                        ),
                      );
                      if (context.mounted &&
                          error == null &&
                          !exits.any((e) => e.familyId == d.familyId)) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('已退出家庭，其他成员仍在家中')),
                        );
                        if (widget.familyId != null) Navigator.pop(context);
                      }
                    }
                  },
                  child: const Text('退出家庭'),
                ),
              const Divider(),
            ],
            for (final h in homes) ...[
              Text(
                '${h.name} · ${_short(h.familyId)}',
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
                      '${p.name} · ${_short(p.ref)}${p.mine ? " · 我委托的管理员" : ""}',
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

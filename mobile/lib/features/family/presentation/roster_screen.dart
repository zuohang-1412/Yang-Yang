import 'monthly.dart';

import 'package:yangyang/app/design.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';

import '../../identity/data/identity_repository.dart';
import 'invitation_widgets.dart';
import 'family_card.dart';
import 'partnership.dart';
import 'wedding.dart';
import 'notes.dart';
import 'seedling.dart';
import 'appointment.dart';
import 'check_in.dart';
import 'questions.dart';
import 'wishes.dart';
import 'elder_invitation_screen.dart';

class RosterScreen extends ConsumerStatefulWidget {
  const RosterScreen({
    super.key,
    this.familyId,
    this.overview,
    this.selectedRef,
  });
  final FamilyOverview? overview;
  final String? familyId;
  final String? selectedRef;
  @override
  ConsumerState<RosterScreen> createState() => _RosterState();
}

class _RosterState extends ConsumerState<RosterScreen> {
  List<Departure> exits = [];
  final _childKey = GlobalKey();
  late String? _focus = widget.selectedRef;
  FamilyOverview? _overview;
  final _session = IdentityRepository.sessionRevision.value;
  bool get _current =>
      mounted && _session == IdentityRepository.sessionRevision.value;

  bool _canDissolve(Departure d) =>
      d.canDissolve &&
      homes.any(
        (h) =>
            h.familyId == d.familyId &&
            h.name == d.name &&
            h.rosterVersion == d.rosterVersion &&
            h.founder &&
            h.people.length == 1 &&
            h.people.single.ref == d.target &&
            !h.people.single.child,
      );

  void _locateChild() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final anchor = _childKey.currentContext;
      if (_current && anchor != null) {
        Scrollable.ensureVisible(anchor, alignment: .25);
      }
    });
  }

  Future<void> _addChild(FamilyOverview home) async {
    final result = await context.push<Object>('/register-child', extra: home);
    if (!_current || result == null) return;
    _focus = result is String ? result : null;
    await load();
    if (!mounted || !_current || error != null || _focus == null) return;
    if (!(_overview?.children.any((c) => c.childRef == _focus) ?? false)) {
      _focus = null;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('这份档案已不在家庭名单里')));
    }
  }

  Future<void> _inviteElder(FamilyOverview home, ChildSummary child) async {
    final sent = await context.push<bool>(
      '/invite-elder',
      extra: (home: home, child: child),
    );
    if (!_current || sent != true) return;
    await load();
    if (mounted && _current) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('长辈邀请已发送')));
    }
  }

  Future<void> _archive() async {
    await context.push<Object?>('/children');
    if (_current) await load();
  }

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
    if (busy || !_current) return;
    setState(() {
      busy = true;
      error = null;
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
      if (!_current) return;
      final updated = widget.overview == null
          ? null
          : await ref
                .read(identityProvider)
                .authenticated((api, token) => api.myFamilies(token));
      if (_current) {
        setState(() {
          _overview = updated?.items
              .where((h) => h.familyId == widget.familyId)
              .firstOrNull;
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
        if (_focus != null) _locateChild();
      }
    } catch (_) {
      if (_current) {
        setState(() {
          _overview = null;
          homes = [];
          exits = [];
          error = switch (change?.action) {
            'dissolve' => '请刷新名单，确认家庭是否已解散。',
            'leave' => '退出结果待核对，请刷新家庭名单。',
            _ => '暂时无法读取家庭名单，请刷新。',
          };
        });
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
                  title: const Text('本机副本'),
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

  bool _leaving = false;
  Future<void> _leave(Departure d) async {
    if (_leaving) return;
    _leaving = true;
    try {
      await _confirmDeparture(d);
    } finally {
      _leaving = false;
    }
  }

  Future<void> _confirmDeparture(Departure d) async {
    final closing = _canDissolve(d);
    if (!_current || busy || (!closing && d.block.isNotEmpty)) return;
    final action = closing ? 'dissolve' : 'leave';
    final repo = ref.read(identityProvider);
    final revision = IdentityRepository.sessionRevision.value;
    late ExitPlan plan;
    try {
      plan = await repo.authenticated(
        (a, t) => a.previewExit(
          RosterChange(
            familyId: d.familyId,
            rosterVersion: d.rosterVersion,
            action: action,
            target: d.target,
          ),
          t,
        ),
      );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('请在可信设备上刷新家庭名单后重试')));
      }
      return;
    }
    if (!mounted || revision != IdentityRepository.sessionRevision.value) {
      return;
    }
    Widget guarded(Widget child) => ValueListenableBuilder(
      valueListenable: IdentityRepository.sessionRevision,
      builder: (_, value, _) =>
          value == revision && mounted ? child : const SizedBox.shrink(),
    );
    final simple =
        closing &&
        plan.files.isEmpty &&
        !plan.handover &&
        plan.before == plan.after;
    if (!simple) {
      final proceed = await Navigator.push<bool>(
        context,
        MaterialPageRoute(
          builder: (c) => guarded(
            Scaffold(
              appBar: AppBar(title: Text(closing ? '解散前请核对' : '退出前请核对')),
              body: SafeArea(
                child: ListView(
                  padding: const EdgeInsets.all(20),
                  children: [
                    Text(
                      '${d.name} · ${_short(d.familyId)}',
                      style: Leaf.title,
                    ),
                    const SizedBox(height: 16),
                    if (closing)
                      const Text('家里只剩你。解散后无法恢复，个人资料和其他家庭会保留。')
                    else
                      const Facts([
                        (Icons.home_outlined, '只有你离开', '小家会保留，其他家人仍是成员。'),
                        (
                          Icons.key_outlined,
                          '本家权限和相关邀请失效',
                          '管理、照护和共享权限将失效。重新加入需再次邀请和授权。',
                        ),
                        (
                          Icons.archive_outlined,
                          '保留个人资料和历史署名',
                          '账号、其他家庭和个人 5 GB 空间保留。家庭共享额度停用，个人套餐继续。已存的副本无法收回。',
                        ),
                      ]),
                    if (plan.files.isNotEmpty || plan.before != plan.after)
                      Text(
                        '本人文件 ${plan.files.length} 份 · ${plan.used} 字节。模拟额度 ${plan.before} → ${plan.after} 字节（1000 字节代表 1 GB），预计超额 ${(plan.used - plan.after).clamp(0, plan.used)} 字节。',
                      ),
                    if (plan.handover) const Text('未生效的本家付费交接失效，已生效责任保留至本期末。'),
                    for (final f in plan.files)
                      Text('样本 #${f.sample} · ${f.checksum.substring(0, 12)}'),
                    if (plan.files.isNotEmpty)
                      const Text('个人文件会复制到这台设备。原件保留，取消也会保留已存的副本。'),
                    const SizedBox(height: 20),
                    FilledButton(
                      onPressed: () => Navigator.pop(c, true),
                      style: FilledButton.styleFrom(backgroundColor: Leaf.clay),
                      child: Text(plan.files.isEmpty ? '下一步' : '迁移并核对'),
                    ),
                    TextButton(
                      onPressed: () => Navigator.pop(c),
                      child: Text(closing ? '取消' : '暂不退出'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      if (!mounted || proceed != true) return;
    }
    late int proof;
    try {
      proof = await repo.migrateForExit(plan, revision);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('迁移未完成，家庭未变更。')));
      }
      return;
    }
    if (!mounted || revision != IdentityRepository.sessionRevision.value) {
      return;
    }
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => guarded(
        AlertDialog(
          scrollable: true,
          title: Text(closing ? '解散这个家？' : '退出这个家？'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('${d.name} · ${_short(d.familyId)}', style: Leaf.title),
              const SizedBox(height: 10),
              if (plan.files.isNotEmpty)
                Text('已核对 ${plan.files.length} 份个人文件。'),
              Text(
                closing
                    ? '只剩你一人。解散后无法恢复，个人资料和其他家庭不受影响。'
                    : '其他家人会留下。想再加入，需要重新邀请。',
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(closing ? '取消' : '返回'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Leaf.clay),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(closing ? '确认解散' : '确认退出'),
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
          action: action,
          proof: proof,
          target: d.target,
        ),
      );
      if (mounted &&
          _current &&
          error == null &&
          !exits.any((e) => e.familyId == d.familyId)) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(closing ? '家庭已解散' : '已退出家庭')));
        if (widget.familyId != null) Navigator.pop(context);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(identityProvider);
    final overview = _overview;
    final partner = overview?.members
        .where((m) => m.relation == 'partner')
        .firstOrNull;
    final current = homes
        .where((h) => h.familyId == overview?.familyId)
        .firstOrNull;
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
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: AbsorbPointer(
              absorbing: busy,
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 10, 20, 36),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      height: 3,
                      child: busy ? const LinearProgressIndicator() : null,
                    ),
                    if (!busy &&
                        exits.isEmpty &&
                        homes.isEmpty &&
                        overview == null)
                      Note(
                        Icons.info_outline_rounded,
                        error ?? '目前没有可管理或退出的家庭。',
                      ),
                    for (final h in homes) ...[
                      Surface(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${h.name} · ${_short(h.familyId)}',
                              style: Leaf.title,
                            ),
                            if (h.canRename)
                              TextButton.icon(
                                onPressed: () => renameHome(h),
                                icon: const Icon(Icons.edit_outlined, size: 18),
                                label: const Text('修改小家名称'),
                              ),
                          ],
                        ),
                      ),
                      const Section('家庭成员'),
                      Surface(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (final p in h.people.where(
                              (p) =>
                                  !(overview?.children.any(
                                        (c) => c.childRef == p.ref,
                                      ) ??
                                      false),
                            ))
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  if (p != h.people.first)
                                    const Divider(height: 22),
                                  Row(
                                    children: [
                                      Icon(
                                        p.child
                                            ? Icons.spa_outlined
                                            : Icons.person_outline_rounded,
                                        color: Leaf.soft,
                                        size: 21,
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Text(
                                          '${p.name}${h.people.any((other) => other.ref != p.ref && other.name == p.name) ? " · ${_short(p.ref)}" : ""}${p.mine ? " · 我委托的管理员" : ""}',
                                        ),
                                      ),
                                    ],
                                  ),
                                  Wrap(
                                    children: [
                                      if (p.candidate)
                                        action(h, p, 'assign', '指定管理员'),
                                      if (p.mine)
                                        action(
                                          h,
                                          p,
                                          h.grantsName
                                              ? 'deny_name'
                                              : 'allow_name',
                                          h.grantsName ? '撤销更名权' : '授权更名',
                                        ),
                                      if (p.mine)
                                        action(h, p, 'cancel', '取消委托'),
                                      if (p.removable)
                                        action(h, p, 'remove', '移除成员'),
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
                        ),
                      ),
                      if (!h.founder ||
                          h.people.any((p) => p.candidate || p.mine))
                        Padding(
                          padding: const EdgeInsets.only(top: 9),
                          child: Text(
                            h.founder
                                ? '可委托一人管理名单。管理名单不会获得照护或账本权限。'
                                : '你可以管理名单。管理名单不会获得照护或账本权限。',
                            style: Leaf.caption,
                          ),
                        ),
                    ],
                    if (overview != null)
                      FamilyChildren(
                        home: overview,
                        selectedRef: _focus,
                        selectedKey: _childKey,
                        onAddChild: () => _addChild(overview),
                        onArchive: _archive,
                        onInviteElder: (c) => _inviteElder(overview, c),
                        refresh: () => load(),
                      ),
                    if (!busy &&
                        error == null &&
                        overview != null &&
                        partner != null &&
                        overview.familyId == widget.familyId) ...[
                      Section('我的伴侣 · ${partner.profile.nickname}'),
                      Surface(
                        padding: 0,
                        child: Column(
                          children: [
                            FamilyLink(
                              Icons.calendar_today_outlined,
                              '共同领证日',
                              () => Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => WeddingPage(
                                    overview.familyId,
                                    partner.profile,
                                    current?.rosterVersion ??
                                        overview.rosterVersion,
                                  ),
                                ),
                              ),
                              note: '确认日期、设置伴侣称呼',
                              tone: Leaf.ochre,
                              tint: Leaf.cream,
                            ),
                            const Divider(height: 1, indent: 16, endIndent: 16),
                            FamilyLink(
                              Icons.question_answer_outlined,
                              '双人问答',
                              () => Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => QuestionsPage(
                                    overview.familyId,
                                    partner.profile,
                                    ref.read(identityProvider),
                                  ),
                                ),
                              ),
                              note: '都回答后才互见，也可以跳过',
                            ),
                            const Divider(height: 1, indent: 16, endIndent: 16),
                            FamilyLink(
                              Icons.favorite_border,
                              '共同心愿清单',
                              () => Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => WishesPage(
                                    ref.read(identityProvider),
                                    family: overview.familyId,
                                    partner: partner.profile,
                                  ),
                                ),
                              ),
                              note: '安排约会，记录实现的那一天',
                            ),
                            const Divider(height: 1, indent: 16, endIndent: 16),
                            FamilyLink(
                              Icons.mail_outline,
                              '双人留言',
                              () => Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => NotesPage(
                                    overview.familyId,
                                    partner.profile,
                                    ref.read(identityProvider),
                                  ),
                                ),
                              ),
                              note: '只给彼此的文字、表情和语音便条',
                            ),
                            const Divider(height: 1, indent: 16, endIndent: 16),
                            FamilyLink(
                              Icons.eco_outlined,
                              '共同养一株苗',
                              () => Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => SeedlingPage(
                                    overview.familyId,
                                    partner.profile,
                                    ref.read(identityProvider),
                                  ),
                                ),
                              ),
                              note: '一起解锁贴纸，装饰两个人的封面',
                            ),
                            const Divider(height: 1, indent: 16, endIndent: 16),
                            FamilyLink(
                              Icons.alarm,
                              '相约提醒',
                              () => Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => AppointmentPage(
                                    overview.familyId,
                                    partner.profile,
                                    ref.read(identityProvider),
                                  ),
                                ),
                              ),
                              note: '叫醒或见面，由对方决定是否提醒',
                            ),
                            const Divider(height: 1, indent: 16, endIndent: 16),
                            FamilyLink(
                              Icons.place,
                              '主动报平安',
                              () => Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => CheckInPage(
                                    overview.familyId,
                                    partner.profile,
                                    ref.read(identityProvider),
                                  ),
                                ),
                              ),
                              note: '手动发送到达或离开，可选一次位置',
                            ),
                            const Divider(height: 1, indent: 16, endIndent: 16),
                            FamilyLink(
                              Icons.calendar_month,
                              '两人月报',
                              () => Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => MonthlyPage(
                                    overview.familyId,
                                    partner.profile,
                                    ref.read(identityProvider),
                                  ),
                                ),
                              ),
                              note: '一起选择本月想留下的事',
                            ),
                            const Divider(height: 1, indent: 16, endIndent: 16),
                            PartnershipPanel(
                              overview.familyId,
                              partner.profile.nickname,
                              () async {
                                if (mounted) Navigator.pop(context);
                              },
                              homeName: current?.name ?? overview.name,
                            ),
                          ],
                        ),
                      ),
                    ],
                    if (exits.isNotEmpty) ...[
                      Section(
                        exits.length == 1 && _canDissolve(exits.single)
                            ? '解散与记录'
                            : '退出与记录',
                      ),
                      Surface(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (final d in exits) ...[
                              if (widget.familyId == null || homes.isEmpty)
                                Text(
                                  '${d.name} · ${_short(d.familyId)}',
                                  style: Leaf.title,
                                ),
                              if (_canDissolve(d))
                                OutlinedButton.icon(
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: Leaf.clay,
                                  ),
                                  icon: const Icon(
                                    Icons.delete_outline_rounded,
                                    size: 20,
                                  ),
                                  label: const Text('解散家庭'),
                                  onPressed: () => _leave(d),
                                )
                              else if (d.block.isNotEmpty)
                                Text(
                                  d.block.contains('解除情侣关系')
                                      ? '退出前，请先解除伴侣关系。'
                                      : d.canDissolve
                                      ? '名单有变化，请刷新。'
                                      : d.block == '本家需保留一位建家人。'
                                      ? '家中还有其他成员，需保留一位建家人。'
                                      : d.block,
                                )
                              else
                                OutlinedButton(
                                  onPressed: () => _leave(d),
                                  child: const Text('退出家庭'),
                                ),
                              const SizedBox(height: 10),
                            ],

                            TextButton(
                              onPressed: copies,
                              child: const Text('查看本机副本'),
                            ),
                          ],
                        ),
                      ),
                    ] else if (!busy)
                      TextButton(
                        onPressed: copies,
                        child: const Text('查看本机副本'),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

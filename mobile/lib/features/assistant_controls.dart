import 'package:yangyang/app/design.dart';

import 'action_permission.dart';
import 'action_check.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'preference.dart';
import '../api/client.g.dart';
import 'identity/data/identity_repository.dart';

class AssistantControls extends ConsumerStatefulWidget {
  const AssistantControls(this.settings, this.revision, {super.key});
  final bool settings;
  final int revision;
  @override
  ConsumerState<AssistantControls> createState() => AssistantControlsState();
}

class AssistantControlsState extends ConsumerState<AssistantControls> {
  late final repo = ref.read(identityProvider);
  late final data = repo.authenticated((api, token) async {
    final profile = await api.myProfile(token);
    final homes = await api.myFamilies(token);
    return (
      profile: profile,
      rosters: {for (final h in homes.items) h.familyId: h.rosterVersion},
      homes: {for (final h in homes.items) h.familyId: h.name},
    );
  });

  @override
  Widget build(BuildContext context) {
    ref.watch(identityProvider);
    return ValueListenableBuilder(
      valueListenable: IdentityRepository.sessionRevision,
      builder: (_, revision, _) {
        if (revision != widget.revision) {
          return Scaffold(
            appBar: AppBar(),
            body: const Center(child: Text('账号已切换，请重新打开助手。')),
          );
        }
        return FutureBuilder(
          future: data,
          builder: (_, snapshot) {
            final value = snapshot.data;
            if (value == null) {
              return Scaffold(
                body: Center(
                  child: Text(snapshot.hasError ? '无法核对身份，请返回重试。' : '正在核对身份…'),
                ),
                appBar: AppBar(),
              );
            }
            return AssistantPanel(
              profile: value.profile,
              eligibility: () => repo.authenticated((api, token) async {
                final policy = await api.preferencePolicy(token);
                if (policy.owner != value.profile.yangyangId ||
                    revision != IdentityRepository.sessionRevision.value) {
                  throw StateError('session');
                }
                return policy.allowed;
              }),
              homes: value.homes,
              settings: widget.settings,
              lookup: (id) => repo.authenticated((api, token) async {
                final me = await api.myProfile(token);
                if (me.yangyangId != value.profile.yangyangId) {
                  throw StateError('session');
                }
                if (id == null) return '${me.nickname} · ${me.yangyangId}';
                final home = (await api.myFamilies(token)).items
                    .singleWhere((h) => h.familyId == id);
                if (home.rosterVersion != value.rosters[id] ||
                    home.name != value.homes[id]) {
                  throw StateError('family');
                }
                return '${home.name} · ${home.members.length + home.children.length} 位成员';
              }),
            );
          },
        );
      },
    );
  }
}

class AssistantPanel extends StatefulWidget {
  const AssistantPanel({
    required this.profile,
    required this.homes,
    required this.lookup,
    this.eligibility,
    this.settings = false,
    super.key,
  });
  final Profile profile;
  final Future<bool> Function()? eligibility;
  final Map<String, String> homes;
  final Future<String> Function(String?) lookup;
  final bool settings;
  @override
  State<AssistantPanel> createState() => _PanelState();
}

class _PanelState extends State<AssistantPanel> {
  String? selected;
  late bool settings = widget.settings;
  ActionPermission scope(String kind) =>
      ActionPermission.forGrant([widget.profile.yangyangId, selected, kind]);
  late ActionPermission view, memory;
  void bind() {
    view = scope('view')..addListener(viewChanged);
    memory = scope('memory')..addListener(memoryChanged);
  }

  void unbind() {
    view.removeListener(viewChanged);
    memory.removeListener(memoryChanged);
  }

  void viewChanged() => setState(clear);
  void memoryChanged() => setState(() {
    accessRevision++;
    checkingPreferences = false;
  });
  @override
  void initState() {
    super.initState();
    bind();
  }

  @override
  void dispose() {
    unbind();
    super.dispose();
  }

  String? result, target;
  bool failed = false;
  int generation = 0;
  void clear() {
    generation++;
    result = target = null;
    failed = false;
  }

  final history = <String>[];
  bool checkingPreferences = false;
  int permissionRevision = 0;
  int accessRevision = 0;
  bool summary = false;
  void record(String action, bool passed) {
    final time = DateTime.now().toString().split('.').first;
    final scope = selected == null ? '本人昵称与秧秧 ID' : '家庭名称与人数';
    history.insert(
      0,
      '$time · $scope · ${passed ? "允许本次查看" : "未通过，无可用范围"} · $action',
    );
    if (history.length > 10) history.removeLast();
  }

  Future<bool> checkPreference() async {
    final space = selected;
    await widget.lookup(space);
    return widget.eligibility!();
  }

  @override
  void didUpdateWidget(AssistantPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.profile.yangyangId != widget.profile.yangyangId ||
        selected != null &&
            oldWidget.homes[selected] != widget.homes[selected]) {
      clear();
      checkingPreferences = false;
      unbind();
      selected = null;
      bind();
      history.clear();
    }
  }

  Future<void> query({bool draft = false}) async {
    if (!view.allowed) return;
    setState(clear);
    final ticket = generation;
    try {
      final answer = await widget.lookup(selected);
      if (mounted && ticket == generation && view.allowed) {
        setState(() {
          summary = draft;
          result = answer;
          record(draft ? '起草摘要' : '查询当前对象', true);
        });
      }
    } catch (_) {
      if (mounted && ticket == generation && view.allowed) {
        setState(() {
          failed = true;
          checkingPreferences = false;
          accessRevision++;
          permissionRevision++;
          history.clear();
          record(draft ? '起草摘要' : '查询当前对象', false);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final ids = <String?>[null, ...widget.homes.keys];
    String label(String? id) =>
        id == null ? '个人空间' : '${widget.homes[id]} · ${ids.indexOf(id)}';
    return Scaffold(
      appBar: AppBar(
        title: Text(settings ? '助手设置' : '我和家人的信息'),
        actions: [
          IconButton(
            tooltip: settings ? '查看资料' : '助手设置',
            icon: Icon(
              settings ? Icons.people_outline_rounded : Icons.tune_rounded,
            ),
            onPressed: () => setState(() {
              settings = !settings;
              checkingPreferences = false;
            }),
          ),
        ],
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          key: ValueKey(settings),
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 36),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (ids.length > 1) ...[
                Wrap(
                  spacing: 8,
                  runSpacing: 5,
                  children: [
                    for (final id in ids)
                      ChoiceChip(
                        label: Text(label(id)),
                        selected: selected == id,
                        onSelected: (yes) {
                          if (yes) {
                            setState(() {
                              clear();
                              history.clear();
                              checkingPreferences = false;
                              unbind();
                              selected = id;
                              bind();
                            });
                          }
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 12),
              ],
              if (!settings) ...[
                Surface(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Mark(
                            selected == null
                                ? Icons.badge_outlined
                                : Icons.home_outlined,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              selected == null ? '我的资料' : label(selected),
                              style: Leaf.title,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      Text(
                        selected == null
                            ? '查看当前账号的昵称和秧秧 ID。'
                            : '查看这个小家的名称和成员人数。',
                        style: Leaf.caption,
                      ),
                      const SizedBox(height: 12),
                      if (!view.allowed && !view.pending)
                        const Text('查看权限不可用，请到右上角的助手设置中核对。'),
                      if (failed) const Text('暂时无法核对，请检查网络或重新选择家庭。'),
                      if (result != null) ...[
                        Surface(
                          color: Leaf.mint,
                          child: Text(
                            summary
                                ? '摘要草稿：${label(selected)}，$result。'
                                : '查询结果：$result',
                          ),
                        ),
                        const SizedBox(height: 12),
                      ],
                      FilledButton(
                        onPressed: view.allowed ? query : null,
                        child: Text(selected == null ? '查看我的秧秧 ID' : '查看小家人数'),
                      ),
                      TextButton(
                        onPressed: view.allowed
                            ? () => query(draft: true)
                            : null,
                        child: const Text('生成简短摘要'),
                      ),
                      if (result != null && target == null)
                        TextButton(
                          onPressed: () => setState(() => target = result),
                          child: const Text('选为待办对象'),
                        ),
                      if (target != null) Text('待办对象：$target'),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  '切换空间或离开后清空结果。查看和生成摘要不会创建待办或通知家人。',
                  style: Leaf.caption,
                ),
              ] else ...[
                const Note(
                  Icons.shield_outlined,
                  '你可以调整助手能查看和记住的内容。切换空间后，设置单独生效。',
                  title: '权限与偏好',
                ),
                const SizedBox(height: 16),
                if (widget.eligibility != null)
                  PreferenceBox(
                    key: ValueKey((
                      widget.profile.yangyangId,
                      selected,
                      preferences: accessRevision,
                    )),
                    owner: widget.profile.yangyangId,
                    space: selected ?? 'personal',
                    label: label(selected),
                    check: checkPreference,
                    assistantEnabled: memory.allowed,
                    onRefresh: (busy) => setState(() {
                      checkingPreferences = busy;
                      permissionRevision++;
                    }),
                  ),

                const SizedBox(height: 10),
                Surface(
                  padding: 0,
                  child: ExpansionTile(
                    leading: const Icon(Icons.verified_user_outlined),
                    key: ValueKey((
                      widget.profile.yangyangId,
                      selected,
                      permissions: permissionRevision,
                    )),
                    title: const Text('助手权限中心'),
                    children: [
                      for (final item in [
                        (
                          '查看',
                          selected == null ? '本人昵称与秧秧 ID' : '家庭名称与人数',
                          '查询或起草摘要',
                          '仅本次，每次重新核对身份与空间',
                          history.isEmpty ? '暂无查询' : history.join('\n'),
                        ),
                        (
                          '记忆',
                          '查询结果与摘要',
                          '保存供以后使用',
                          '未授权，须本人在我的偏好另行确认输入',
                          '无记忆授权',
                        ),
                        ('执行', '当前对象与草稿', '改动或发送', '未授权，选为待办对象也不会执行', '无执行授权'),
                      ])
                        ListTile(
                          title: Text(item.$1),
                          subtitle: Text(
                            '对象：${label(selected)} · ${item.$2}\n用途：${item.$3}\n期限与规则：${item.$4}\n本次授权历史（最近十次）：${item.$5}',
                          ),
                        ),
                      for (final entry in <(String, ActionPermission)>[
                        ('查看 · 查询、摘要与邀请', view),
                        if (widget.eligibility != null)
                          ('记忆 · 保存偏好与生成建议', memory),
                        for (final g in fixtures(
                          widget.profile.yangyangId,
                          selected,
                        ))
                          (
                            '执行 · ${g.$3.title} · ${g.$4}',
                            ActionPermission.forGrant([
                              g.$1,
                              g.$2,
                              g.$3.name,
                              g.$4,
                            ]),
                          ),
                      ])
                        ExpansionTile(
                          key: ObjectKey(entry.$2),
                          title: Text(entry.$1),
                          children: [
                            PermissionControls(
                              item: entry.$2,
                              title: entry.$1,
                              verify: () async {
                                if (entry.$2 == memory) {
                                  return checkPreference();
                                }
                                await widget.lookup(selected);
                                return true;
                              },
                            ),
                          ],
                        ),
                      if (checkingPreferences)
                        const Text("偏好核对中，完成后请重新展开")
                      else if (widget.eligibility != null && !failed)
                        PreferenceBox(
                          permissionsOnly: true,
                          owner: widget.profile.yangyangId,
                          space: selected ?? 'personal',
                          label: label(selected),
                          check: checkPreference,
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 18),
                ExpansionTile(
                  title: const Text('操作演示', style: Leaf.caption),
                  subtitle: const Text('仅供体验，不会实际执行', style: Leaf.caption),
                  children: [
                    ActionCheck(
                      owner: widget.profile.yangyangId,
                      space: selected,
                      label: label(selected),
                      lookup: widget.lookup,
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class SentInvitationCheck extends StatefulWidget {
  const SentInvitationCheck(this.load, {this.invitation, super.key});
  final PartnerInvitation? invitation;
  final Future<List<PartnerInvitation>> Function(String, String?) load;
  @override
  State<SentInvitationCheck> createState() => _SentState();
}

class _SentState extends State<SentInvitationCheck> {
  late String input = widget.invitation?.partner.yangyangId ?? '';
  String message = '';
  PartnerInvitation? match;
  int generation = 0;

  Future<void> check([String? original]) async {
    original ??= widget.invitation?.invitationId;
    FocusScope.of(context).unfocus();
    final id = input.trim().toUpperCase();
    final ticket = ++generation;
    final valid = RegExp(r'^YY[0-9]{10}$').hasMatch(id);
    setState(() {
      match = null;
      message = valid ? '正在核对…' : '请输入 YY 开头、后接 10 位数字的完整 ID。';
    });
    if (!valid) return;
    try {
      final items = await widget.load(id, original);
      if (!mounted || ticket != generation) return;
      final item = items
          .where(
            (i) =>
                i.direction == 'sent' &&
                i.status == 'pending' &&
                i.partner.yangyangId == id &&
                (original == null || original == i.invitationId) &&
                DateTime.parse(i.expiresAt).isAfter(DateTime.now()),
          )
          .firstOrNull;
      setState(() {
        if (item == null) {
          message = original == null ? '未找到你发出的有效邀请。' : '这条邀请已失效，请重新核对。';
        } else if (original == null) {
          match = item;
          message = '已发给 $id，等待对方回应。';
        } else {
          message =
              '待回应 · ${item.partner.nickname} · $id\n伴侣邀请将于 ${DateTime.parse(item.expiresAt).toLocal().toString().substring(0, 16)} 到期。';
        }
      });
    } catch (_) {
      if (mounted && ticket == generation) {
        setState(() => message = '无法核对邀请，请重试。');
      }
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (widget.invitation case final item?)
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(item.partner.nickname, style: Leaf.title),
          subtitle: Text(input),
        )
      else
        TextField(
          textCapitalization: TextCapitalization.characters,
          autocorrect: false,
          enableSuggestions: false,
          decoration: const InputDecoration(labelText: '对方的完整秧秧 ID'),
          onChanged: (value) => setState(() {
            generation++;
            input = value;
            match = null;
            message = '';
          }),
        ),
      const SizedBox(height: 14),
      FilledButton(onPressed: () => check(), child: const Text('核对邀请')),
      const SizedBox(height: 12),
      if (message.isNotEmpty) Text(message),
      if (match case final item?)
        FilledButton(
          onPressed: () => check(item.invitationId),
          child: const Text('查看待回应邀请'),
        ),
    ],
  );
}

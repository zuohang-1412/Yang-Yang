import 'package:yangyang/app/design.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../../children/presentation/parent_actions.dart';
import 'elder_invitation_card.dart';
import '../../identity/presentation/profile_avatar.dart';
import 'partnership.dart';
import 'wedding.dart';
import 'invitation_widgets.dart';

class FamilyCard extends StatelessWidget {
  const FamilyCard({
    required this.home,
    this.selectedRef,
    this.selectedKey,
    required this.onAddChild,
    required this.refresh,
    required this.onInviteElder,
    required this.onManage,
    super.key,
  });
  final VoidCallback? onAddChild;
  final VoidCallback onManage;
  final ValueChanged<ChildSummary>? onInviteElder;
  final Future<void> Function()? refresh;
  final FamilyOverview home;
  final String? selectedRef;
  final GlobalKey? selectedKey;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _Members(home),
      const SizedBox(height: 14),
      Surface(
        padding: 0,
        child: Column(
          children: [
            FamilyLink(Icons.spa_outlined, '添加孩子', onAddChild),
            FamilyLink(
              Icons.tune_rounded,
              '家庭管理',
              onManage,
              tone: Leaf.ochre,
              tint: Leaf.cream,
            ),
            if (refresh != null)
              for (final m in home.members.where(
                (m) => m.relation == 'partner',
              )) ...[
                PartnershipPanel(
                  home.familyId,
                  m.profile.nickname,
                  refresh!,
                  key: ValueKey(home.familyId),
                  homeName: home.name,
                ),
                FamilyLink(
                  Icons.calendar_today_outlined,
                  '共同领证日',
                  () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => WeddingPage(
                        home.familyId,
                        m.profile,
                        home.rosterVersion,
                      ),
                    ),
                  ),
                  note: '与对方分别确认 · 设置对方称呼',
                ),
              ],
            FamilyLink(
              Icons.account_tree_outlined,
              '家庭关系',
              () => context.push('/family-relations', extra: home.familyId),
              note: '切换视角、查看称呼和个人备注',
            ),
          ],
        ),
      ),
      if (home.children.isNotEmpty) ...[
        const SizedBox(height: 14),
        Surface(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (index, child) in home.children.indexed) ...[
                if (index != 0) const Divider(height: 30),
                if (selectedRef == child.childRef)
                  Semantics(
                    key: selectedKey,
                    liveRegion: true,
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Text(
                        '正在查看档案 ${index + 1}',
                        style: const TextStyle(
                          color: Color(0xFF175C3D),
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  )
                else if (home.children.length > 1)
                  Text('档案 ${index + 1}'),
                Text(
                  '孩子档案 · ${child.nickname}',
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 19,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  child.parentNickname.isEmpty
                      ? '仅家庭成员 · 未确认亲属关系，未共享内容'
                      : '家长代管 · ${child.parentNickname}是${child.parentRole == 'mother' ? '妈妈' : '爸爸'}',
                ),
                ParentActions(
                  key: ValueKey(child.childRef),
                  home: home,
                  child: child,
                  refresh: refresh,
                ),
                for (final link in child.linkedElders)
                  Padding(
                    padding: const EdgeInsets.only(top: 6, bottom: 4),
                    child: Text(
                      '${link.profile.nickname} · ${elderRoles[link.role]} · 邀请尾号 ${link.invitationTail}',
                      style: const TextStyle(
                        height: 1.5,
                        color: Color(0xFF27583D),
                      ),
                    ),
                  ),
                if (child.canInviteElder) const SizedBox(height: 10),
                if (child.canInviteElder)
                  OutlinedButton.icon(
                    onPressed: onInviteElder == null
                        ? null
                        : () => onInviteElder!(child),
                    icon: const Icon(Icons.people_outline),
                    label: const Text('邀请长辈'),
                  ),
              ],
            ],
          ),
        ),
      ],
      const SizedBox(height: 14),
    ],
  );
}

class _Members extends StatefulWidget {
  const _Members(this.home);
  final FamilyOverview home;
  @override
  State<_Members> createState() => _MembersState();
}

class _MembersState extends State<_Members> {
  bool list = false;
  @override
  Widget build(BuildContext context) {
    final h = widget.home;
    void view() => context.push('/family-relations', extra: h.familyId);
    Widget tab(bool active, String name) => Semantics(
      selected: list == active,
      child: InkWell(
        onTap: () => setState(() => list = active),
        child: Container(
          decoration: BoxDecoration(
            color: list == active ? Colors.white : null,
            borderRadius: BorderRadius.circular(9),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          child: Text(
            name,
            style: TextStyle(
              fontWeight: FontWeight.w600,
              fontSize: 13,
              color: list == active ? Leaf.green : Leaf.soft,
            ),
          ),
        ),
      ),
    );
    Widget tile(
      String name,
      String role, {
      String? id,
      String preset = '',
      String photo = '',
    }) {
      final portrait = accountPortrait(preset, photo);
      final avatar = role == '我' && id != null
          ? ProfileAvatar(owner: id, preset: preset, photo: photo, size: 50)
          : id != null
          ? AvatarImage(
              size: 50,
              avatar: portrait?.avatar ?? 'he',
              photo: portrait?.photo,
            )
          : CircleAvatar(
              radius: 25,
              backgroundColor: Leaf.mint,
              child: Text(
                name.isEmpty ? '？' : name.characters.first,
                style: Leaf.title,
              ),
            );
      if (list) {
        return ListTile(
          contentPadding: EdgeInsets.zero,
          onTap: view,
          leading: avatar,
          title: Text(name),
          subtitle: id == null || role == '我' ? null : Text(id),
          trailing: Text(role, style: Leaf.caption),
        );
      }
      return InkWell(
        onTap: view,
        borderRadius: BorderRadius.circular(12),
        child: SizedBox(
          width: 100,
          child: Column(
            children: [
              avatar,
              const SizedBox(height: 7),
              Text(
                name,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Leaf.title.copyWith(fontSize: 16),
              ),
              Text(role, style: Leaf.caption.copyWith(fontSize: 13)),
            ],
          ),
        ),
      );
    }

    Widget adult(FamilyMember m) => tile(
      m.profile.nickname,
      switch (m.relation) {
        'me' => '我',
        'partner' => '伴侣',
        'parent' => '家长',
        'elder' => '长辈',
        _ => '家人',
      },
      id: m.profile.yangyangId,
      preset: m.avatar,
      photo: m.avatarPhoto,
    );
    final pair = h.members
        .where((m) => m.relation == 'me' || m.relation == 'partner')
        .toList();
    final others = h.members.where((m) => !pair.contains(m));
    final title = Text(h.name, style: Leaf.title);
    final tabs = Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: const Color(0xffedf2ec),
        borderRadius: BorderRadius.circular(11),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [tab(false, '关系图'), tab(true, '列表')],
      ),
    );
    return Surface(
      padding: 18,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (MediaQuery.textScalerOf(context).scale(13) > 18) ...[
            title,
            Align(alignment: Alignment.centerLeft, child: tabs),
          ] else
            Row(
              children: [
                Expanded(child: title),
                tabs,
              ],
            ),
          Text(
            h.children.isEmpty
                ? '${h.members.length} 位家人'
                : '${h.members.length + h.children.length} 位成员 · ${h.members.length + h.children.where((c) => c.parentRole == "account_member").length} 个账号',
            style: Leaf.caption,
          ),
          const SizedBox(height: 17),
          if (list) ...[
            for (final m in h.members) adult(m),
            for (final child in h.children) tile(child.nickname, '孩子'),
          ] else ...[
            if (others.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 15),
                child: Wrap(
                  alignment: WrapAlignment.center,
                  runSpacing: 10,
                  children: [for (final m in others) adult(m)],
                ),
              ),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (pair.isNotEmpty) adult(pair.first),
                if (pair.length == 2) ...[
                  const Flexible(
                    child: SizedBox(
                      width: 74,
                      height: 50,
                      child: Row(
                        children: [
                          Expanded(child: Divider(color: Color(0xffe3b7a4))),
                          Icon(
                            Icons.favorite_rounded,
                            size: 17,
                            color: Color(0xffd98769),
                          ),
                          Expanded(child: Divider(color: Color(0xffe3b7a4))),
                        ],
                      ),
                    ),
                  ),
                  adult(pair.last),
                ],
              ],
            ),
            if (h.children.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 16),
                child: Wrap(
                  alignment: WrapAlignment.center,
                  runSpacing: 10,
                  children: [
                    for (final child in h.children) tile(child.nickname, '孩子'),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }
}

import "../../family_groups.dart";
import '../../care/presentation/basic_care.dart';
import "../../museum.dart";
import "../../oral_history.dart";
import "../../parent_assistance.dart";
import '../../children/presentation/growth_screen.dart';

import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/design.dart';

import '../../../api/client.g.dart';
import '../../children/presentation/parent_actions.dart';
import '../../identity/presentation/profile_avatar.dart';
import 'elder_invitation_card.dart';
import 'invitation_widgets.dart';

class FamilyCard extends StatelessWidget {
  const FamilyCard({required this.home, required this.onManage, super.key});
  final FamilyOverview home;
  final void Function(ChildSummary?) onManage;

  @override
  Widget build(BuildContext context) {
    final kids = home.children;
    final accounts =
        home.members.length +
        home.boundChildren +
        kids.where((c) => c.parentRole == 'account_member').length;
    final count = kids.isEmpty
        ? '${home.members.length} 位家人'
        : '${home.members.length + kids.length} 位成员 · $accounts 个账号';
    final waiting = kids.where(
      (c) => c.parentInvitations.any(
        (n) => n.canReview || (n.direction == 'received' && !n.recipientAgreed),
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Surface(
        padding: 0,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _HomeHeading(home.name, count),
            _Members(home.members, kids, onManage),
            AssistanceButton(family: home.familyId),
            MuseumButton(home.familyId),
            FamilyGroupsButton(home.familyId),
            OralButton(home.familyId),
            if (waiting.isNotEmpty)
              TextButton.icon(
                icon: const Icon(Icons.mail_outline, size: 18),
                label: Text(
                  waiting.length == 1
                      ? '${waiting.first.nickname}有邀请待确认'
                      : '${waiting.length} 位孩子有邀请待确认',
                ),
                onPressed: () => onManage(waiting.first),
              ),
            const Divider(height: 1, indent: 16, endIndent: 16),
            Row(
              children: [
                _Link(
                  Icons.account_tree_outlined,
                  '家庭关系',
                  () => context.push('/family-relations', extra: home.familyId),
                ),
                Container(width: 1, height: 18, color: Leaf.line),
                _Link(Icons.tune_rounded, '家庭管理', () => onManage(null)),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _HomeHeading extends StatelessWidget {
  const _HomeHeading(this.name, this.count);
  final String name, count;
  @override
  Widget build(BuildContext context) => Stack(
    children: [
      Positioned.fill(
        child: Image.asset(
          'assets/cottage.png',
          fit: BoxFit.cover,
          alignment: const Alignment(.4, .22),
          excludeFromSemantics: true,
        ),
      ),
      const Positioned.fill(
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: [Color(0xffedf5df), Color(0xfaedf5df), Color(0x10edf5df)],
              stops: [0, .42, .84],
            ),
          ),
        ),
      ),
      FractionallySizedBox(
        widthFactor: .69,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 19, 0, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                header: true,
                child: Text(name, style: Leaf.title.copyWith(fontSize: 22)),
              ),
              const SizedBox(height: 4),
              Text(count, style: Leaf.caption.copyWith(color: Leaf.ink)),
            ],
          ),
        ),
      ),
    ],
  );
}

class _Link extends StatelessWidget {
  const _Link(this.icon, this.text, this.open);
  final IconData icon;
  final String text;
  final VoidCallback open;
  @override
  Widget build(BuildContext context) => Expanded(
    child: TextButton(
      onPressed: open,
      style: TextButton.styleFrom(minimumSize: const Size(0, 52)),
      child: Wrap(
        spacing: 7,
        crossAxisAlignment: WrapCrossAlignment.center,
        alignment: WrapAlignment.center,
        children: [Icon(icon, size: 18), Text(text)],
      ),
    ),
  );
}

class _Members extends StatelessWidget {
  const _Members(this.members, this.children, this.manage);
  final List<ChildSummary> children;
  final ValueChanged<ChildSummary> manage;
  final List<FamilyMember> members;
  String role(FamilyMember m) => switch (m.relation) {
    'me' => '我',
    'partner' => '伴侣',
    'parent' => '家长',
    'elder' => '长辈',
    _ => '家人',
  };

  Widget avatar(FamilyMember m) {
    final p = accountPortrait(m.avatar, m.avatarPhoto);
    return m.relation == 'me'
        ? ProfileAvatar(
            owner: m.profile.yangyangId,
            preset: m.avatar,
            photo: m.avatarPhoto,
            size: 46,
          )
        : p == null
        ? CircleAvatar(
            radius: 23,
            backgroundColor: Leaf.sky,
            child: Text(
              m.profile.nickname.isEmpty
                  ? '？'
                  : m.profile.nickname.characters.first,
              style: Leaf.title.copyWith(color: Leaf.lake),
            ),
          )
        : AvatarImage(size: 46, avatar: p.avatar, photo: p.photo);
  }

  void showMembers(BuildContext context) => showModalBottomSheet<void>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    builder: (context) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        children: [
          const Text('家人账号', style: Leaf.title),
          for (final m in members)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: avatar(m),
              title: Text('${m.profile.nickname} · ${role(m)}'),
              subtitle: SelectableText(
                m.profile.yangyangId,
                style: Leaf.caption,
              ),
            ),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final people = [
      ...members.where((m) => m.relation == 'me'),
      ...members.where((m) => m.relation == 'partner'),
      ...members.where((m) => m.relation != 'me' && m.relation != 'partner'),
    ];
    final total = people.length + children.length;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 14),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final columns = total.clamp(1, 3);
          final width = (constraints.maxWidth / columns)
              .clamp(0.0, 132.0)
              .toDouble();
          Widget tile(
            Widget icon,
            String name,
            String relation,
            VoidCallback tap,
            String hint,
          ) => SizedBox(
            width: width,
            child: Semantics(
              button: true,
              hint: hint,
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: tap,
                child: Column(
                  children: [
                    icon,
                    const SizedBox(height: 7),
                    Text(
                      name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Leaf.title.copyWith(fontSize: 15),
                      textAlign: TextAlign.center,
                    ),
                    Text(relation, style: Leaf.caption.copyWith(fontSize: 13)),
                  ],
                ),
              ),
            ),
          );
          return Wrap(
            alignment: WrapAlignment.center,
            runSpacing: 16,
            children: [
              for (final m in people)
                tile(
                  avatar(m),
                  m.profile.nickname,
                  role(m),
                  () => showMembers(context),
                  '查看家人账号',
                ),
              for (final (index, child) in children.indexed)
                tile(
                  _childAvatar(child),
                  child.nickname,
                  children.where((c) => c.nickname == child.nickname).length > 1
                      ? '孩子 · ${index + 1}'
                      : '孩子',
                  () => manage(child),
                  '在家庭管理中查看',
                ),
            ],
          );
        },
      ),
    );
  }
}

Widget _childAvatar(ChildSummary child) => CircleAvatar(
  radius: 23,
  backgroundColor: Leaf.cream,
  child: Text(
    child.nickname.isEmpty ? '？' : child.nickname.characters.first,
    style: Leaf.title.copyWith(color: Leaf.ochre),
  ),
);

class FamilyChildren extends StatelessWidget {
  const FamilyChildren({
    required this.home,
    required this.refresh,
    required this.onAddChild,
    required this.onInviteElder,
    required this.onArchive,
    this.selectedRef,
    this.selectedKey,
    super.key,
  });
  final FamilyOverview home;
  final Future<void> Function() refresh;
  final VoidCallback onAddChild, onArchive;
  final ValueChanged<ChildSummary> onInviteElder;
  final String? selectedRef;
  final GlobalKey? selectedKey;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Section(
        '孩子',
        trailing: TextButton.icon(
          onPressed: onAddChild,
          icon: const Icon(Icons.add_rounded, size: 19),
          label: const Text('添加孩子'),
        ),
      ),
      Surface(
        padding: 0,
        child: Column(
          children: [
            for (final (i, child) in home.children.indexed) ...[
              _ChildRow(
                key: ValueKey(child.childRef),
                home: home,
                child: child,
                number: i + 1,
                focusKey: selectedRef == child.childRef ? selectedKey : null,
                refresh: refresh,
                onInviteElder: () => onInviteElder(child),
              ),
              const Divider(height: 1, indent: 16, endIndent: 16),
            ],
            FamilyLink(
              Icons.menu_book_outlined,
              '孩子的档案',
              onArchive,
              tone: Leaf.ochre,
              tint: Leaf.cream,
            ),
          ],
        ),
      ),
    ],
  );
}

class _ChildRow extends StatefulWidget {
  const _ChildRow({
    required this.home,
    required this.child,
    required this.number,
    required this.refresh,
    required this.onInviteElder,
    this.focusKey,
    super.key,
  });
  final FamilyOverview home;
  final ChildSummary child;
  final int number;
  final GlobalKey? focusKey;
  final Future<void> Function() refresh;
  final VoidCallback onInviteElder;
  @override
  State<_ChildRow> createState() => _ChildRowState();
}

class _ChildRowState extends State<_ChildRow> {
  late bool _open =
      widget.focusKey != null || widget.child.parentInvitations.isNotEmpty;

  @override
  void didUpdateWidget(_ChildRow old) {
    super.didUpdateWidget(old);
    if ((old.focusKey == null && widget.focusKey != null) ||
        widget.child.parentInvitations.any(
          (n) => !old.child.parentInvitations.any(
            (a) => a.invitationId == n.invitationId,
          ),
        )) {
      _open = true;
    }
  }

  @override
  Widget build(BuildContext context) {
    final child = widget.child;
    final canOpen =
        child.parentNickname.isNotEmpty ||
        child.canInviteParent ||
        child.canInviteJoint ||
        child.canInviteElder ||
        child.parentInvitations.isNotEmpty ||
        child.linkedElders.isNotEmpty;
    final pending = child.parentInvitations.isNotEmpty;
    final role = child.parentNickname.isEmpty
        ? '未确认亲属关系 · 未共享'
        : '${child.parentNickname}是${child.parentRole == "mother" ? "妈妈" : "爸爸"}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          key: widget.focusKey,
          expanded: canOpen ? _open : null,
          child: ListTile(
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 16,
              vertical: 5,
            ),
            leading: _childAvatar(child),
            title: Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(child.nickname, style: Leaf.title.copyWith(fontSize: 17)),
                if (widget.home.children.length > 1)
                  Text('档案 ${widget.number}', style: Leaf.caption),
              ],
            ),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(role, style: Leaf.caption),
                if (child.ageMode.isNotEmpty)
                  Text(switch (child.ageMode) {
                    'shared' => '亲子共读 · 家长代记，无需开户',
                    'school' => '成长模式 · 没有本人手机可继续代管，有手机可从原档案授权绑定',
                    'teen' => '青少年模式 · 本人可申请独立管理，需全部有效监护人确认',
                    'ordinary' => '普通模式 · 成年不自动结束代管',
                    _ => '生日待核实',
                  }, style: Leaf.caption),
                if (child.sharedTarget.isNotEmpty)
                  TextButton(
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) =>
                            GrowthScreen(readingTarget: child.sharedTarget),
                      ),
                    ),
                    child: const Text('一起共读并代记'),
                  ),
                for (final parent in child.otherParents)
                  Text(
                    '${parent.nickname}是${parent.role == "mother" ? "妈妈" : "爸爸"}',
                    style: Leaf.caption,
                  ),
              ],
            ),
            onTap: canOpen ? () => setState(() => _open = !_open) : null,
            trailing: canOpen
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (MediaQuery.textScalerOf(context).scale(14) <= 18 &&
                          MediaQuery.sizeOf(context).width >= 350)
                        Text(
                          _open
                              ? '收起'
                              : pending
                              ? '有邀请'
                              : child.canInviteParent ||
                                    child.canInviteElder ||
                                    child.canInviteJoint
                              ? '管理'
                              : '详情',
                          style: Leaf.caption.copyWith(color: Leaf.green),
                        ),
                      Icon(
                        _open
                            ? Icons.expand_less_rounded
                            : Icons.expand_more_rounded,
                        color: Leaf.green,
                      ),
                    ],
                  )
                : null,
          ),
        ),
        if (canOpen)
          Visibility(
            visible: _open,
            maintainState: true,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Divider(height: 16),
                  ParentActions(
                    home: widget.home,
                    child: child,
                    refresh: widget.refresh,
                  ),
                  if (child.parentNickname.isNotEmpty &&
                      child.linkedElders.isNotEmpty)
                    OutlinedButton.icon(
                      icon: const Icon(Icons.volunteer_activism_outlined),
                      label: const Text('长辈照护权限'),
                      onPressed: () => openCarePermissions(
                        context,
                        familyId: widget.home.familyId,
                        ref: child.childRef,
                        name: child.nickname,
                      ),
                    ),
                  for (final link in child.linkedElders)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 5),
                      child: Text(
                        '${link.profile.nickname} · ${elderRoles[link.role]} · 邀请尾号 ${link.invitationTail}',
                        style: Leaf.caption,
                      ),
                    ),
                  if (child.canInviteElder) ...[
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: widget.onInviteElder,
                      icon: const Icon(Icons.people_outline),
                      label: const Text('邀请长辈'),
                    ),
                  ],
                ],
              ),
            ),
          ),
      ],
    );
  }
}

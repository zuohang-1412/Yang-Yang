import 'package:yangyang/app/design.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../../children/presentation/parent_actions.dart';
import 'elder_invitation_card.dart';
import 'partnership.dart';

class FamilyCard extends StatelessWidget {
  const FamilyCard({
    required this.home,
    this.selectedRef,
    this.selectedKey,
    required this.onAddChild,
    required this.refresh,
    required this.onInviteElder,
    super.key,
  });
  final VoidCallback? onAddChild;
  final ValueChanged<ChildSummary>? onInviteElder;
  final Future<void> Function()? refresh;
  final FamilyOverview home;
  final String? selectedRef;
  final GlobalKey? selectedKey;

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(bottom: 24),
    padding: const EdgeInsets.all(20),
    decoration: BoxDecoration(
      color: Colors.white,
      border: Border.all(color: Leaf.line),
      borderRadius: BorderRadius.circular(24),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Mark(Icons.home_outlined),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                home.name,
                style: const TextStyle(
                  fontSize: 23,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          home.children.isEmpty
              ? '${home.members.length} 位成员 · ${home.members.any((m) => m.relation == 'partner') ? '已确认伴侣关系' : '情侣关系已解除'}'
              : '${home.members.length + home.children.length} 位成员 · ${home.members.length + home.children.where((c) => c.parentRole == 'account_member').length} 个账号',
          style: Leaf.caption,
        ),
        const SizedBox(height: 10),
        FilledButton.tonalIcon(
          onPressed: refresh == null
              ? null
              : () => context.push('/family-relations', extra: home.familyId),
          icon: const Icon(Icons.account_tree_outlined),
          label: const Text('家庭关系'),
        ),
        for (final member in home.members) ...[
          const Divider(height: 30),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      member.profile.nickname,
                      style: const TextStyle(
                        fontSize: 19,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      member.profile.yangyangId,
                      style: const TextStyle(color: Color(0xFF526754)),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              DecoratedBox(
                decoration: BoxDecoration(
                  color: Leaf.cream,
                  borderRadius: BorderRadius.circular(22),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 7,
                  ),
                  child: Text(switch (member.relation) {
                    'me' => '我',
                    'partner' => '伴侣',
                    'parent' => '家长',
                    'elder' => '长辈',
                    _ => '家人',
                  }),
                ),
              ),
            ],
          ),
        ],
        if (refresh != null)
          for (final m in home.members.where((m) => m.relation == 'partner'))
            PartnershipPanel(
              home.familyId,
              m.profile.nickname,
              refresh!,
              key: ValueKey(home.familyId),
            ),
        for (final (index, child) in home.children.indexed) ...[
          const Divider(height: 30),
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
            child.nickname,
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 19),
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
                style: const TextStyle(height: 1.5, color: Color(0xFF27583D)),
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
        const SizedBox(height: 22),
        OutlinedButton.icon(
          onPressed: onAddChild,
          icon: const Icon(Icons.person_add_alt_1_outlined),
          label: const Text('添加孩子'),
        ),
        const SizedBox(height: 18),
        const Row(
          children: [
            Icon(Icons.lock_outline_rounded, size: 17),
            SizedBox(width: 6),
            Expanded(child: Text('彼此的私人记录仍仅本人可见。')),
          ],
        ),
      ],
    ),
  );
}

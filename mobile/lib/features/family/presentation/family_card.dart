import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../../children/presentation/parent_actions.dart';

class FamilyCard extends StatelessWidget {
  const FamilyCard({
    required this.home,
    required this.onAddChild,
    required this.refresh,
    required this.onInviteElder,
    super.key,
  });
  final VoidCallback? onAddChild;
  final ValueChanged<ChildSummary>? onInviteElder;
  final Future<void> Function()? refresh;
  final FamilyOverview home;

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(bottom: 24),
    padding: const EdgeInsets.all(20),
    decoration: BoxDecoration(
      color: const Color(0xFFE6EEDC),
      borderRadius: BorderRadius.circular(24),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Icon(Icons.home_outlined, color: Color(0xFF216545), size: 30),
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
              ? '${home.members.length} 位成员 · 已确认伴侣关系'
              : '${home.members.length + home.children.length} 位成员 · ${home.members.length} 个账号',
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
                  color: const Color(0xFFFFFBF1),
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
        for (final child in home.children) ...[
          const Divider(height: 30),
          Text(
            child.nickname,
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 19),
          ),
          const SizedBox(height: 4),
          Text(
            '家长代管 · ${child.parentNickname}是${child.parentRole == 'mother' ? '妈妈' : '爸爸'}',
          ),
          ParentActions(
            key: ValueKey(child.childRef),
            home: home,
            child: child,
            refresh: refresh,
          ),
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

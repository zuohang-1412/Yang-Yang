import '../../care/presentation/basic_care.dart';
import '../../care/presentation/sibling_care.dart';

import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import 'elder_invitation_card.dart';

class ElderFamilyCard extends StatelessWidget {
  const ElderFamilyCard({required this.home, super.key});
  final ElderFamily home;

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
                home.familyName,
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 23,
                ),
              ),
            ),
          ],
        ),
        for (final tie in home.ties) ...[
          const Divider(height: 30),
          Text(
            '我是${tie.childName}的${elderRoles[tie.role]}',
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 19),
          ),
          const SizedBox(height: 5),
          Text(
            '邀请尾号 ${tie.invitationTail}',
            style: const TextStyle(height: 1.6),
          ),
          Text(
            '邀请人 · ${tie.inviterNickname}',
            style: const TextStyle(color: Color(0xFF526754), fontSize: 16),
          ),
          if (home.familyId.isNotEmpty && tie.relationId.isNotEmpty)
            FilledButton.icon(
              icon: const Icon(Icons.volunteer_activism_outlined),
              onPressed: () => openBasicCare(
                context,
                familyId: home.familyId,
                ref: tie.relationId,
                elder: true,
                name: tie.childName,
              ),
              label: Text('${tie.childName}的日常照护'),
            ),
        ],
        if (home.ties.length > 1)
          FilledButton(
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => SiblingCare(home)),
            ),
            child: const Text('切换孩子 · 午睡照护'),
          ),
        const SizedBox(height: 18),
        const Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: EdgeInsets.only(top: 3),
              child: Icon(Icons.lock_outline_rounded, size: 18),
            ),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                '家长可按孩子关闭或恢复日常照护。账本和相册需另行授权。',
                style: TextStyle(fontSize: 16, height: 1.5),
              ),
            ),
          ],
        ),
      ],
    ),
  );
}

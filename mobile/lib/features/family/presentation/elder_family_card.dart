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
        ],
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
                '在「时光」查看照护记录，点底部「＋」选择「照护」来添加。家长可以按孩子关闭或恢复权限。账本和相册需另行授权。',
                style: TextStyle(fontSize: 16, height: 1.5),
              ),
            ),
          ],
        ),
      ],
    ),
  );
}

import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';

class InvitationHistory extends StatelessWidget {
  const InvitationHistory({required this.items, super.key});
  final List<PartnerInvitation> items;

  String _result(PartnerInvitation item) => switch (item.status) {
    'withdrawn' => '已撤回',
    'declined' => '已拒绝',
    'expired' => '已过期',
    _ => '已结束',
  };

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const SizedBox(height: 32),
      const Text(
        '已结束的邀请',
        style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
      ),
      for (final item in items)
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(item.partner.nickname),
          subtitle: Text(
            '${item.direction == 'sent' ? '发出' : '收到'} · ${item.partner.yangyangId}',
          ),
          trailing: Text(
            _result(item),
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
        ),
    ],
  );
}

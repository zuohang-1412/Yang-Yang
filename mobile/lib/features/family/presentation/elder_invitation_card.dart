import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';

const elderRoles = {
  'maternal_grandmother': '姥姥',
  'maternal_grandfather': '姥爷',
  'paternal_grandfather': '爷爷',
  'paternal_grandmother': '奶奶',
};

class ElderInvitationCard extends StatelessWidget {
  const ElderInvitationCard({
    required this.item,
    required this.childNumber,
    required this.onDecision,
    super.key,
  });
  final ElderInvitation item;
  final int? childNumber;
  final ValueChanged<String>? onDecision;
  bool get sent => item.direction == 'sent';
  String get verification {
    final id = item.invitationId.toUpperCase();
    final prefix = childNumber == null ? '' : '档案 $childNumber · ';
    return '$prefix邀请尾号 ${id.length > 6 ? id.substring(id.length - 6) : id}';
  }

  String get about =>
      '${item.familyName} · ${item.childName}的${elderRoles[item.role]}';

  Future<void> _confirm(BuildContext context, String action) async {
    final label = switch (action) {
      'accept' => '确认加入',
      'decline' => '确认拒绝',
      _ => '确认撤回',
    };
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(switch (action) {
          'accept' => '加入这个小家？',
          'decline' => '拒绝长辈邀请？',
          _ => '撤回长辈邀请？',
        }),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              about,
              style: const TextStyle(fontWeight: FontWeight.w700, height: 1.6),
            ),
            Text(verification),
            const SizedBox(height: 8),
            Text(
              '${sent ? '受邀人' : '邀请人'}  ${item.other.nickname}\n${item.other.yangyangId}',
            ),
            const SizedBox(height: 16),
            Text(
              action == 'accept'
                  ? '用当前账号加入，其他家人需另行确认。不会获得代管或监护资格。加入后能看到家庭名、邀请人和你与孩子的称呼。默认可查看和记录这个孩子的睡眠、饮食和排便。家长可随时关闭。账本和相册需另行授权。其他孩子的权限不变。'
                  : '本次邀请将结束，不改变已有关系或授权。',
              style: const TextStyle(height: 1.6),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(label),
          ),
        ],
      ),
    );
    if (confirmed == true && context.mounted) onDecision?.call(action);
  }

  @override
  Widget build(BuildContext context) {
    final pending = item.status == 'pending';
    final status = switch (item.status) {
      'accepted' => '已加入',
      'withdrawn' => '已撤回',
      'declined' => '已拒绝',
      'expired' => '已过期',
      'stale' => '已失效',
      _ => '待确认',
    };
    final expiry = DateTime.parse(item.expiresAt).toLocal();
    return Container(
      padding: const EdgeInsets.all(18),
      margin: const EdgeInsets.only(bottom: 16),
      decoration: BoxDecoration(
        color: pending ? const Color(0xFFE6EEDC) : const Color(0xFFF2F2E9),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '${sent ? '发给' : '来自'}${item.other.nickname}的长辈邀请 · $status',
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 6),
          if (item.childName.isNotEmpty)
            Text(about, style: const TextStyle(fontSize: 16, height: 1.5)),
          Text(
            item.other.yangyangId,
            style: const TextStyle(color: Color(0xFF526754)),
          ),
          Text(verification),
          if (pending) ...[
            const SizedBox(height: 8),
            Text(
              '有效至 ${expiry.year} 年 ${expiry.month} 月 ${expiry.day} 日 ${TimeOfDay.fromDateTime(expiry).format(context)}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 10),
            if (!sent)
              FilledButton(
                onPressed: onDecision == null
                    ? null
                    : () => _confirm(context, 'accept'),
                child: const Text('查看长辈邀请'),
              ),
            TextButton(
              onPressed: onDecision == null
                  ? null
                  : () => _confirm(context, sent ? 'withdraw' : 'decline'),
              child: Text(sent ? '撤回长辈邀请' : '拒绝长辈邀请'),
            ),
          ],
        ],
      ),
    );
  }
}

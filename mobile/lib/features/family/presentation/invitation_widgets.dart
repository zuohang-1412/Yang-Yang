import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/design.dart';

import '../../../api/client.g.dart';

String deadline(PartnerInvitation item) {
  final date = DateTime.parse(item.expiresAt).toLocal();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${date.month} 月 ${date.day} 日 ${two(date.hour)}:${two(date.minute)}';
}

class FamilyLink extends StatelessWidget {
  const FamilyLink(
    this.icon,
    this.label,
    this.open, {
    this.note,
    this.tint = Leaf.mint,
    this.tone = Leaf.green,
    super.key,
  });
  final IconData icon;
  final String label;
  final String? note;
  final VoidCallback? open;
  final Color tint, tone;
  @override
  Widget build(BuildContext context) => ListTile(
    enabled: open != null,
    onTap: open,
    minTileHeight: 62,
    leading: Container(
      width: 35,
      height: 35,
      decoration: BoxDecoration(
        color: tint,
        borderRadius: BorderRadius.circular(11),
      ),
      child: Icon(icon, size: 20, color: tone),
    ),
    title: Text(label, style: Leaf.title.copyWith(fontSize: 16)),
    subtitle: note == null
        ? null
        : Text(note!, style: Leaf.caption.copyWith(fontSize: 13)),
    trailing: const Icon(
      Icons.chevron_right_rounded,
      size: 19,
      color: Color(0xff92a49b),
    ),
  );
}

class InviteHero extends StatelessWidget {
  const InviteHero(this.item, this.open, {super.key});
  final PartnerInvitation? item;
  final VoidCallback open;
  @override
  Widget build(BuildContext context) {
    final pending = item;
    final sent = pending?.direction == 'sent';
    return Container(
      margin: const EdgeInsets.only(bottom: 15),
      padding: const EdgeInsets.fromLTRB(20, 20, 10, 20),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(25),
        gradient: const LinearGradient(
          colors: [Color(0xfffff7e6), Color(0xfff8eedb)],
        ),
      ),
      child: Row(
        children: [
          Expanded(
            flex: 6,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '●  ${pending == null
                      ? '我的小家'
                      : sent
                      ? '已发出伴侣邀请'
                      : '收到伴侣邀请'}',
                  style: const TextStyle(
                    color: Leaf.ochre,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 11),
                Text(
                  pending == null
                      ? '和家人一起\n建立小家'
                      : sent
                      ? '等待${pending.partner.nickname}\n确认邀请'
                      : '${pending.partner.nickname}邀请你\n一起建个家',
                  style: Leaf.title.copyWith(fontSize: 24, height: 1.32),
                ),
                if (pending != null) ...[
                  const SizedBox(height: 7),
                  Text(
                    '${deadline(pending)} 前有效',
                    style: Leaf.caption.copyWith(fontSize: 13),
                  ),
                ],
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: open,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 44),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                  ),
                  iconAlignment: IconAlignment.end,
                  icon: const Icon(Icons.arrow_forward_rounded, size: 17),
                  label: Text(pending == null ? '邀请伴侣' : '查看邀请'),
                ),
              ],
            ),
          ),
          Expanded(
            flex: 5,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(18),
              child: Image.asset(
                pending == null ? 'assets/cottage.png' : 'assets/letter.png',
                excludeFromSemantics: true,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class PendingInvite extends StatelessWidget {
  const PendingInvite(this.item, this.open, {super.key});
  final PartnerInvitation item;
  final VoidCallback open;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: Surface(
      padding: 0,
      color: const Color(0xfffff5e2),
      child: FamilyLink(
        Icons.mail_outline_rounded,
        item.direction == 'sent'
            ? '等待${item.partner.nickname}确认邀请'
            : '${item.partner.nickname}邀请你一起建家',
        open,
        note: '伴侣邀请 · 有效至 ${deadline(item)}',
        tint: Leaf.cream,
        tone: Leaf.ochre,
      ),
    ),
  );
}

class PartnerCard extends StatelessWidget {
  const PartnerCard(this.partner, {super.key});
  final Profile partner;
  @override
  Widget build(BuildContext context) => Surface(
    child: Row(
      children: [
        const CircleAvatar(
          radius: 27,
          backgroundColor: Leaf.sky,
          child: Icon(Icons.person_outline_rounded, color: Leaf.lake),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(partner.nickname, style: Leaf.title),
              Text(partner.yangyangId, style: Leaf.caption),
            ],
          ),
        ),
      ],
    ),
  );
}

class Facts extends StatelessWidget {
  const Facts(this.items, {super.key});
  final List<(IconData, String, String)> items;
  @override
  Widget build(BuildContext context) => Surface(
    child: Column(
      children: [
        for (final (i, entry) in items.indexed) ...[
          if (i > 0) const SizedBox(height: 18),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(entry.$1, color: Leaf.green, size: 21),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(entry.$2, style: Leaf.title.copyWith(fontSize: 16)),
                    const SizedBox(height: 4),
                    Text(entry.$3, style: Leaf.caption),
                  ],
                ),
              ),
            ],
          ),
        ],
      ],
    ),
  );
}

class InviteReview extends StatelessWidget {
  const InviteReview(this.item, {super.key});
  final PartnerInvitation item;
  Future<void> _confirm(BuildContext context, bool accept) async {
    final sent = item.direction == 'sent';
    final name = item.partner.nickname;
    final action = accept
        ? '接受并建家'
        : sent
        ? '撤回'
        : '拒绝';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        scrollable: true,
        title: Text(accept ? '和$name一起建家？' : '$action这份邀请？'),
        content: Text(
          '$name · ${item.partner.yangyangId}\n\n${accept ? '你们将成为伴侣，共同管理新家的名称和成员名单。原来的家庭都会保留，不会合并，私人记录不会自动共享。' : '这份邀请将失效，双方不会建家。以后可以重新发起邀请。'}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            style: accept
                ? null
                : FilledButton.styleFrom(backgroundColor: Leaf.clay),
            child: Text('确认$action'),
          ),
        ],
      ),
    );
    if (confirmed == true && context.mounted) Navigator.pop(context, accept);
  }

  @override
  Widget build(BuildContext context) {
    final sent = item.direction == 'sent';
    final name = item.partner.nickname;
    return Scaffold(
      appBar: AppBar(title: const Text('伴侣邀请')),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              PartnerCard(item.partner),
              const SizedBox(height: 24),
              Text(
                sent ? '等待$name确认' : '$name邀请你一起建家',
                style: Leaf.title.copyWith(fontSize: 23),
              ),
              const SizedBox(height: 5),
              Text('有效至 ${deadline(item)}', style: Leaf.caption),
              const SizedBox(height: 19),
              const Facts([
                (Icons.favorite_border_rounded, '确认伴侣关系', '双方同意后才会成为伴侣。'),
                (
                  Icons.add_home_outlined,
                  '一起建立新家',
                  '新家与已有家庭相互独立。只有你明确分享的内容，家人才可以看到。',
                ),
                (Icons.lock_outline_rounded, '私人记录保持私密', '彼此的日记、照片等不会自动共享。'),
              ]),
              const SizedBox(height: 20),
              if (!sent) ...[
                FilledButton(
                  onPressed: () => _confirm(context, true),
                  child: const Text('接受并建家'),
                ),
                const SizedBox(height: 10),
                FilledButton.tonal(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('暂不处理'),
                ),
              ],
              const SizedBox(height: 8),
              TextButton(
                onPressed: () => _confirm(context, false),
                child: Text(
                  sent ? '撤回邀请' : '拒绝邀请',
                  style: const TextStyle(color: Leaf.clay),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

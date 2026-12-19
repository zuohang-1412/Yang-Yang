import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';

class ProfileReviewPanel extends StatelessWidget {
  const ProfileReviewPanel({
    super.key,
    required this.review,
    required this.children,
    required this.cancel,
    required this.reuse,
  });
  final ProfileReview review;
  final List<ChildSummary> children;
  final VoidCallback cancel;
  final ValueChanged<String> reuse;

  String _label(String kind) => switch (kind) {
    'registration' => '建档人',
    'mother' => '妈妈',
    'father' => '爸爸',
    'maternal_grandmother' => '姥姥',
    'maternal_grandfather' => '姥爷',
    'paternal_grandmother' => '奶奶',
    'paternal_grandfather' => '爷爷',
    _ => '家人',
  };

  String _date(String value) {
    final at = DateTime.parse(value).toLocal();
    return '${at.year} 年 ${at.month} 月 ${at.day} 日 ${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';
  }

  Widget _card(CheckedChild profile) {
    final number =
        children.indexWhere((c) => c.childRef == profile.childRef) + 1;
    return Container(
      margin: const EdgeInsets.only(top: 16),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: const Color(0xFFE6EEDC),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '${profile.nickname} · 档案 $number',
            style: const TextStyle(fontSize: 19, fontWeight: FontWeight.bold),
          ),
          for (final source in profile.sources) ...[
            const Divider(height: 20),
            Text(
              '${_label(source.kind)} · ${source.actorNickname}',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            Text(
              '${source.kind == "registration" ? "建档" : "本人确认"}于 ${_date(source.recordedAt)}',
              style: _note,
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final comparing = review.items.length > 1;
    final sameName =
        comparing && review.items.first.nickname == review.items.last.nickname;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          comparing ? '两份档案均有记录，暂停合并' : '核对要沿用的档案',
          style: const TextStyle(fontSize: 23, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 12),
        if (comparing) ...[
          if (sameName || review.sameBirthday)
            Text(
              '${[if (sameName) "小名相同", if (review.sameBirthday) "生日相同"].join("、")}，仍可能是不同的孩子。',
              style: _note,
            ),
          const Text('请逐项核对建档人和亲属确认记录。两份档案都会保留，不会自动转移关系、权限或内容。', style: _note),
        ] else
          const Text('确认后回到小家查看这份档案，无需重新建档。亲子关系与代管权限仍需单独确认。', style: _note),
        for (final item in review.items) _card(item),
        const SizedBox(height: 18),
        if (!comparing)
          FilledButton(
            onPressed: () => reuse(review.items.single.childRef),
            child: const Text('确认沿用'),
          ),
        OutlinedButton(onPressed: cancel, child: const Text('取消核对')),
      ],
    );
  }
}

const _note = TextStyle(color: Color(0xFF526754), fontSize: 15, height: 1.55);

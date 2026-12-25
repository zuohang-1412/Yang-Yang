import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../../../api/client.g.dart';

String toothName(String p) =>
    '${p[0] == 'U' ? '上' : '下'}${p[1] == 'L' ? '左' : '右'}${p[2]}';

class TeethDialog extends StatefulWidget {
  const TeethDialog(this.card, this.save, {super.key});
  final GrowthCard card;
  final ValueChanged<ToothInput> save;
  @override
  State<TeethDialog> createState() => _TeethState();
}

class _TeethState extends State<TeethDialog> {
  final form = GlobalKey<FormState>();
  late final chart = {for (final t in widget.card.teeth) t.position: t.day};
  String source = '', position = '';
  bool moving = false;
  final day = TextEditingController();
  @override
  void dispose() {
    day.dispose();
    super.dispose();
  }

  Widget cell(String p) {
    final occupied = chart.containsKey(p);
    return Expanded(
      child: TextButton(
        key: ValueKey(p),
        style: TextButton.styleFrom(
          padding: EdgeInsets.zero,
          backgroundColor: position == p
              ? Theme.of(context).colorScheme.secondaryContainer
              : null,
        ),
        onPressed: moving && occupied
            ? null
            : () => setState(() {
                if (!moving) {
                  source = occupied ? p : '';
                  form.currentState?.reset();
                  day.text = chart[p] ?? '';
                }
                position = p;
              }),
        child: Text('${toothName(p)}${occupied ? "✓" : ""}'),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text('${widget.card.child} · 乳牙图'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text('按孩子自己的左右，从门牙向后数。✓ 表示已记录。'),
        for (final jaw in ['U', 'L']) ...[
          Text(jaw == 'U' ? '上排' : '下排'),
          for (final side in ['L', 'R'])
            Row(children: [for (int n = 1; n <= 5; n++) cell('$jaw$side$n')]),
        ],
        if (position.isNotEmpty) ...[
          Text(
            moving
                ? '从${toothName(source)}移到${toothName(position)}'
                : '已选${toothName(position)}',
          ),
          if (source.isNotEmpty) ...[
            Text('原日期 ${chart[source]}'),
            if (!moving)
              TextButton(
                onPressed: () => setState(() => moving = true),
                child: const Text('更正牙位'),
              )
            else
              const Text('请选择空位，保存后清空原位'),
          ],
          Form(
            key: form,
            child: TextFormField(
              controller: day,
              decoration: const InputDecoration(
                labelText: '长出日期',
                hintText: 'YYYY-MM-DD',
              ),
              validator: (v) {
                final raw = v!.trim();
                final date = DateTime.tryParse('${raw}T00:00:00Z');
                if (date == null ||
                    date.year < 1900 ||
                    date.toIso8601String().split('T').first != raw ||
                    date.isAfter(
                      DateTime.now().toUtc().add(const Duration(hours: 8)),
                    )) {
                  return '日期无效或晚于今天（北京时间）';
                }
                if (position == source && raw == chart[source]) {
                  return '请更正日期或牙位';
                }
                return null;
              },
            ),
          ),
        ],
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context, false),
        child: const Text('关闭牙位图'),
      ),
      FilledButton(
        onPressed: position.isEmpty || moving && source == position
            ? null
            : () {
                if (!form.currentState!.validate()) return;
                widget.save(
                  ToothInput(
                    ticket: widget.card.ticket,
                    requestId: const Uuid().v4(),
                    revision: widget.card.toothRevision,
                    source: source,
                    position: position,
                    day: day.text.trim(),
                  ),
                );
                Navigator.pop(context, true);
              },
        child: Text(source.isEmpty ? '保存长牙' : '保存更正'),
      ),
    ],
  );
}

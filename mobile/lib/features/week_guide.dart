import 'package:material_ui/material_ui.dart';

import 'identity/data/identity_repository.dart';
import 'week_book.dart';

// Each chapter describes milestones across the interval, not the selected day.
const stages = [
  (12, '手的发育', '约 4–5 周出现肢芽，约 8 周手指开始形成。到约 12 周，神经与肌肉逐渐协调，可以握拳。'),
  (28, '感知声音', '约 16 周肌肉和骨骼继续发育。约 20 周已有听觉和吞咽能力，约 24 周味蕾发育。'),
  (40, '感知光线', '约 32 周眼睛能开合并感受明暗变化。约 36 周脂肪继续增加。临近分娩时，胎位仍可能变化。'),
];

class _DevelopmentDrawing extends CustomPainter {
  const _DevelopmentDrawing(this.chapter);
  final int chapter;
  @override
  void paint(Canvas canvas, Size size) {
    final ink = Paint()
      ..color = const Color(0xff196259)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final accent = Paint()
      ..color = const Color(0xffbc562c)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    canvas.drawCircle(
      const Offset(60, 44),
      42,
      Paint()..color = const Color(0xffe4f3ef),
    );
    switch (chapter) {
      case 0:
        final hand = Path()
          ..moveTo(48, 72)
          ..quadraticBezierTo(25, 40, 36, 42)
          ..lineTo(46, 50);
        for (final (i, y) in [27.0, 18.0, 23.0, 33.0].indexed) {
          final x = 46.0 + i * 9;
          hand
            ..lineTo(x, y)
            ..quadraticBezierTo(x + 4.5, y - 8, x + 9, y)
            ..lineTo(x + 9, 41);
        }
        hand.quadraticBezierTo(83, 60, 72, 72);
        canvas.drawPath(hand, ink);
        canvas.drawPath(
          Path()
            ..moveTo(49, 53)
            ..quadraticBezierTo(61, 54, 60, 64),
          accent,
        );
      case 1:
        canvas.drawPath(
          Path()
            ..moveTo(53, 37)
            ..cubicTo(52, 7, 104, 15, 84, 48)
            ..cubicTo(74, 58, 80, 74, 60, 68),
          ink,
        );
        canvas.drawPath(
          Path()
            ..moveTo(62, 36)
            ..cubicTo(69, 18, 87, 38, 69, 45)
            ..quadraticBezierTo(59, 48, 66, 55),
          ink,
        );
        for (final x in [27.0, 37.0]) {
          canvas.drawPath(
            Path()
              ..moveTo(x, 32)
              ..quadraticBezierTo(x + 11, 44, x, 56),
            accent,
          );
        }
      case 2:
        canvas.drawPath(
          Path()
            ..moveTo(26, 47)
            ..quadraticBezierTo(60, 10, 94, 47)
            ..quadraticBezierTo(60, 84, 26, 47)
            ..close(),
          ink,
        );
        canvas.drawCircle(const Offset(60, 47), 12, ink);
        canvas.drawCircle(const Offset(60, 47), 5, Paint()..color = ink.color);
        for (final i in [-1, 0, 1]) {
          canvas.drawLine(
            Offset(60.0 + i * 13, 21),
            Offset(60.0 + i * 17, 13),
            accent,
          );
        }
    }
  }

  @override
  bool shouldRepaint(_DevelopmentDrawing oldDelegate) =>
      chapter != oldDelegate.chapter;
}

bool guideAvailable(DateTime now) =>
    !now.isBefore(DateTime(2026, 12, 25)) &&
    now.isBefore(DateTime(2027, 6, 25));

class WeekGuide extends StatefulWidget {
  const WeekGuide(
    this.repo,
    this.owner,
    this.revision, {
    required this.enabled,
    required this.active,
    super.key,
  });
  final IdentityRepository repo;
  final String owner;
  final int revision;
  final bool enabled;
  final bool Function() active;
  @override
  State<WeekGuide> createState() => _WeekGuideState();
}

class _WeekGuideState extends State<WeekGuide> {
  final base = TextEditingController(),
      date = TextEditingController(
        text: DateTime.now().toIso8601String().substring(0, 10),
      ),
      note = TextEditingController();
  WeekBook? book;
  bool busy = false;
  String subject = 'A';
  String? preview, error;
  @override
  void dispose() {
    base.dispose();
    date.dispose();
    note.dispose();
    super.dispose();
  }

  Future<void> apply({
    String? change,
    bool record = false,
    bool? hidden,
  }) async {
    if (busy || !widget.active()) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final next = await widget.repo.weekBook(
        widget.owner,
        widget.revision,
        active: () => mounted && widget.active(),
        expected: book?.version,
        base: change,
        hidden: hidden,
        note: record
            ? (subject: subject, date: date.text, text: note.text.trim())
            : null,
      );
      if (!mounted) return;
      book = next;
      base.text = next.bases.lastOrNull ?? '';
      preview = null;
      if (record) note.clear();
    } on FormatException catch (e) {
      error = e.message;
    } catch (_) {
      error = '无法确认记录，请收起后重新核对';
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  int? days(String? start) {
    if (start == null) return null;
    try {
      return gestation(start, date.text);
    } on FormatException {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = book;
    final start = data?.bases.lastOrNull;
    final d = days(start);
    final proposed = days(base.text);
    final ready = !busy && widget.enabled;
    Widget button(String label, VoidCallback action) =>
        TextButton(onPressed: ready ? action : null, child: Text(label));
    Widget field(String id, String label, TextEditingController c) => TextField(
      key: ValueKey(id),
      controller: c,
      enabled: ready && preview == null && (c == note || note.text.isEmpty),
      autocorrect: false,
      enableSuggestions: false,
      decoration: InputDecoration(labelText: label),
      onChanged: (_) => setState(() {
        error = null;
      }),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (data == null)
          button('孕周手册', () => apply())
        else ...[
          button(
            '收起孕周手册',
            () => setState(() {
              book = null;
              preview = null;
              note.clear();
              error = null;
              subject = 'A';
            }),
          ),
          const Text(
            '本人本机估算 · 不备份。末次月经首日为 0 周 0 天，日期格式 YYYY-MM-DD。暂停保留记录，不自动建档。',
          ),
          field('guideDate', '查询日期', date),
          if (start != null)
            Text('当前基准 $start · ${d == null ? "请核对查询日期" : weekLabel(d)}'),
          if (data.bases.length > 1)
            Text('历次基准（从早到晚设置）\n${data.bases.join(" → ")}'),
          field('guideBase', '末次月经首日', base),
          if (preview != null) ...[
            Text(
              '调整后 $preview · ${weekLabel(proposed!)}\n仅影响新查询和新记录。两个对象的历史日期与笔记保持原样。',
            ),
            button(
              '取消调整',
              () => setState(() {
                base.text = start ?? '';
                preview = null;
              }),
            ),
            button('确认基准日期', () => apply(change: preview)),
          ] else ...[
            if (base.text != start)
              button(
                '预览日期影响',
                () => setState(() {
                  if (proposed == null) {
                    error = '请核对两个日期 YYYY-MM-DD';
                    return;
                  }
                  if (note.text.isNotEmpty) {
                    error = '请先保存或清空笔记';
                    return;
                  }
                  preview = base.text;
                }),
              ),
            if (start != null && base.text == start) ...[
              if (d != null && d >= 0) ...[
                if (data.hidden || !guideAvailable(DateTime.now()))
                  const Text('资料暂停展示，仍可查看本人记录。')
                else if (d >= 280)
                  const Text('超出图文范围（第 1–40 周），不推断分娩或建档。')
                else
                  ...development(d),
                const Text(
                  '科普依据 · 美国卫生与公众服务部女性健康办公室《Stages of pregnancy》\nhttps://womenshealth.gov/pregnancy/youre-pregnant-now-what/stages-pregnancy\n来源更新 2025-09-26 · 本版整理核对 2026-12-25 · 有效至 2027-06-24。仅一般发育过程，非双胎专用，不判断个人发育、诊疗或分娩时间。请向专业医务人员核实。',
                ),
                button(data.hidden ? '恢复资料展示' : '资料纠错与反馈', () {
                  if (data.hidden) {
                    apply(hidden: false);
                    return;
                  }
                  setState(() {
                    error = '请向测试负责人反馈公开条目周次与出处，勿附个人资料。可先在本机停用图文。';
                  });
                }),
                if (!data.hidden) button('停用图文', () => apply(hidden: true)),
              ],
              const Text('单胎用 A。双胎沿用本人固定编号，共用基准日，笔记分别保存。'),
              Wrap(
                children: [
                  for (final id in ['A', 'B'])
                    if (subject == id)
                      Text('正在查看对象 $id')
                    else
                      button(
                        '查看对象 $id',
                        () => setState(() {
                          if (note.text.isNotEmpty) {
                            error = '切换前请先保存或清空笔记';
                            return;
                          }
                          subject = id;
                          error = null;
                        }),
                      ),
                ],
              ),
              if (d != null && d >= 0) ...[
                field('guideNote', '对象 $subject 的笔记', note),
                button('保存对象 $subject 笔记', () => apply(record: true)),
              ],
              for (final row in data.notes.reversed.where(
                (r) => r.note.subject == subject,
              ))
                Text(
                  '对象 $subject · ${row.note.date} · ${weekLabel(gestation(row.base, row.note.date))}\n原基准 ${row.base}\n${row.note.text}',
                ),
            ],
          ],
        ],
        if (error != null) Text(error!),
      ],
    );
  }

  List<Widget> development(int d) {
    final week = d ~/ 7 + 1;
    final i = stages.indexWhere((s) => week <= s.$1);
    final first = i == 0 ? 1 : stages[i - 1].$1 + 1;
    final last = stages[i].$1;
    return [
      Text('第 $week 周 · 发育时间图（1–40 周，深色为本阶段）'),
      Row(
        children: [
          for (var n = 1; n <= 40; n++)
            Expanded(
              child: Container(
                margin: const EdgeInsets.symmetric(horizontal: 1),
                height: n == week ? 26 : 12,
                color: n >= first && n <= last
                    ? const Color(0xff196259)
                    : const Color(0xffcadbd6),
              ),
            ),
        ],
      ),
      Center(
        child: Semantics(
          image: true,
          label: ['手掌与五指轮廓，示意手指形成', '声波传向耳朵，示意听觉发展', '光线照向眼睛，示意感受明暗'][i],
          child: CustomPaint(
            size: const Size(120, 88),
            painter: _DevelopmentDrawing(i),
          ),
        ),
      ),
      Text('第 $first–$last 周 · ${stages[i].$2}（示意，非实际比例）'),
      Text('阶段概览 · ${stages[i].$3}'),
      Text(
        '整理建议（非医嘱） · ${week <= 12
            ? "记下日期依据和待确认的问题"
            : week <= 28
            ? "按对象整理检查资料与提问"
            : "列好随身物品和联络人"}',
      ),
    ];
  }
}

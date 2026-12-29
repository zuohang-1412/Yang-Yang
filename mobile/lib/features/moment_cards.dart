part of 'diary.dart';

typedef _Moment = ({
  DateTime? date,
  _CareEntry? care,
  Map<String, dynamic>? own,
  LifeItem? shared,
  TodoRow? task,
  SpecialDay? anniversary,
  ({int number, LetterInfo info, String state})? envelope,
});

MomentKind? _sharedKind(String content) {
  if (sharedMomentDay(content) == null) return null;
  return MomentKind.fromName(content.substring(0, content.indexOf(' · ')));
}

String _timeOf(DateTime? time) =>
    time == null ? '' : minuteLabel(time).substring(11);

Widget _dayHeading(DateTime? day, int count, {required bool byDay}) {
  final today = DateTime.now();
  final relative = relativeMomentDay(day, today);
  final date = day == null
      ? '日期未知'
      : '${today.year == day.year ? '' : '${day.year} 年 '}${day.month} 月 ${day.day} 日';
  return Padding(
    padding: const EdgeInsets.fromLTRB(2, 10, 2, 12),
    child: Row(
      children: [
        Expanded(
          child: Wrap(
            spacing: 9,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (byDay && day != null) ...[
                if (relative != null)
                  Text(date, style: Leaf.title.copyWith(fontSize: 17)),
                Text(
                  '星期${'一二三四五六日'[day.weekday - 1]}',
                  style: relative == null
                      ? Leaf.title.copyWith(fontSize: 17)
                      : Leaf.caption,
                ),
              ] else ...[
                Text(relative ?? date, style: Leaf.title),
                if (day != null)
                  Text(
                    '${relative != null ? '$date  ' : ''}周${'一二三四五六日'[day.weekday - 1]}',
                    style: Leaf.caption,
                  ),
              ],
            ],
          ),
        ),
        Text('$count 条', style: Leaf.caption),
      ],
    ),
  );
}

Iterable<Widget> _groupedMoments({
  required List<_Moment> records,
  required MomentKind category,
  required Widget Function(_Moment) buildCard,
  required bool searching,
  required bool byDay,
}) sync* {
  final groups = <DateTime?, List<_Moment>>{};
  final totals = <(int, int), List<int>>{};
  final readings = <double>[];
  for (final item in records) {
    final d = item.date;
    groups
        .putIfAbsent(d == null ? null : DateUtils.dateOnly(d), () => [])
        .add(item);
    final own = item.own;
    if (own == null) continue;
    if (category == MomentKind.money && d != null && own['cents'] is int) {
      totals.putIfAbsent((d.year, d.month), () => []).add(own['cents'] as int);
    }
    if (category == MomentKind.health &&
        readings.length < 7 &&
        own['temperature'] is num) {
      readings.add((own['temperature'] as num).toDouble());
    }
  }
  if (readings.isNotEmpty) yield TemperatureTrend(readings.reversed.toList());
  for (final group in groups.entries) {
    final d = group.key;
    final rows = group.value;
    if (d != null) {
      final cents = totals.remove((d.year, d.month));
      if (cents != null) {
        final period = byDay
            ? '${d.month} 月 ${d.day} 日'
            : '${d.year} 年 ${d.month} 月';
        yield Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '$period · 我的${searching ? '匹配' : ''}支出 · ${cents.length} 笔',
                  style: Leaf.caption,
                ),
                Text(
                  momentAmount(cents.reduce((a, b) => a + b)),
                  style: Leaf.title.copyWith(fontSize: 26, color: Leaf.ochre),
                ),
              ],
            ),
          ),
        );
      }
    }
    yield _dayHeading(d, rows.length, byDay: byDay);
    if (category != MomentKind.album) {
      for (final entry in rows) {
        yield buildCard(entry);
      }
      continue;
    }
    // Rows remain lazy inside the page's ListView. Only the opened tile
    // mounts its full controls and full-resolution viewer.
    for (var i = 0; i < rows.length; i += 3) {
      final line = rows.skip(i).take(3).toList();
      yield Padding(
        padding: const EdgeInsets.only(bottom: 5),
        child: Row(
          children: [
            for (var j = 0; j < 3; j++) ...[
              if (j > 0) const SizedBox(width: 5),
              Expanded(
                child: AspectRatio(
                  aspectRatio: 1,
                  child: j < line.length
                      ? buildCard(line[j])
                      : const SizedBox.shrink(),
                ),
              ),
            ],
          ],
        ),
      );
    }
  }
}

class _VideoPoster extends StatefulWidget {
  const _VideoPoster({
    required super.key,
    required this.owner,
    required this.id,
    required this.active,
  });
  final String owner, id;
  final bool Function() active;
  @override
  State<_VideoPoster> createState() => _VideoPosterState();
}

class _VideoPosterState extends State<_VideoPoster> {
  String? poster;
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    bool valid() => mounted && widget.active();
    try {
      await readClip(widget.owner, widget.id, valid, (url) async {
        final bytes = await videoCover(url);
        if (valid()) setState(() => poster = base64Encode(bytes));
      });
    } catch (_) {
      // The video remains playable even if an older codec has no preview.
    }
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      const ColoredBox(color: Leaf.lake),
      if (poster != null)
        StoryPhoto(
          photo: poster,
          digest: null,
          active: widget.active,
          thumbnail: true,
        ),
      const Center(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Icon(
            Icons.play_circle_fill_rounded,
            size: 40,
            color: Colors.white,
          ),
        ),
      ),
    ],
  );
}

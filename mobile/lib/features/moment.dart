import 'package:material_ui/material_ui.dart';

import '../app/design.dart';

/// The picker and timeline use the same categories. The storage format predates
/// them: dates are a flag on diaries and old journals may contain text only.
enum MomentKind {
  all('全部记录', Icons.grid_view_rounded, Leaf.green, Leaf.mint),
  diary('日记', Icons.menu_book_rounded, Leaf.green, Leaf.mint),
  date('约会', Icons.favorite_border_rounded, Leaf.clay, Leaf.blush),
  album('相册', Icons.photo_library_outlined, Leaf.lake, Leaf.sky),
  todo('待办', Icons.checklist_rounded, Leaf.green, Leaf.mint),
  anniversary('纪念日', Icons.cake_outlined, Leaf.clay, Leaf.blush),
  health(
    '健康',
    Icons.monitor_heart_outlined,
    Color(0xff16716d),
    Color(0xffdef3ed),
  ),
  care('照护', Icons.volunteer_activism_outlined, Leaf.clay, Leaf.blush),
  money('账目', Icons.account_balance_wallet_outlined, Leaf.ochre, Leaf.cream),
  shopping(
    '购物清单',
    Icons.shopping_bag_outlined,
    Color(0xff845524),
    Color(0xfff8eedc),
  ),
  schedule(
    '日程',
    Icons.calendar_month_outlined,
    Color(0xff625295),
    Color(0xffeeebff),
  ),
  letter('未来的信', Icons.mail_outline_rounded, Leaf.ochre, Leaf.cream);

  const MomentKind(this.label, this.icon, this.tone, this.tint);
  final String label;
  final IconData icon;
  final Color tone, tint;

  static MomentKind of(Map<String, dynamic> row) {
    if (row['date'] == true) return date;
    if (row['photo'] != null ||
        row['video'] != null ||
        row['photoHash'] != null) {
      return album;
    }
    return fromName(row['kind']) ?? diary;
  }

  static MomentKind? fromName(Object? name) => switch (name) {
    '约会' => date,
    '账目' => money,
    '购物清单' => shopping,
    '健康' => health,
    '日程' => schedule,
    // A shared caption alone never grants access to the attachment.
    '日记' || '时光日记' || '影像' => diary,
    _ => null,
  };
}

// Existing schedule shares store the creation time in their first line.
// Read the explicit start time, just as the author's timeline does.
DateTime? sharedMomentDay(String content) {
  final end = content.indexOf('\n');
  if (end < 0) return null;
  final header = content.substring(0, end);
  final divider = header.indexOf(' · ');
  if (divider < 0) return null;
  final time = DateTime.tryParse(
    header.substring(divider + 3).split(' · ').first,
  )?.toLocal();
  if (time != null && header.substring(0, divider) == '日程') {
    final detail = content.substring(end + 1).split('\n').first;
    if (detail.startsWith('开始 ')) {
      return DateTime.tryParse(detail.substring(3))?.toLocal() ?? time;
    }
  }
  return time;
}

String diaryTitle(Map<String, dynamic> row) {
  final title = (row['title'] as String?)?.trim();
  return title == null || title.isEmpty ? '未命名日记' : title;
}

// Only the first line is metadata. Old entries have no title, even if
// the author happened to start the body with the words "标题".
String? sharedDiaryTitle(String content) {
  if (!content.startsWith('日记 · ') || sharedMomentDay(content) == null) {
    return null;
  }
  final fields = content.split('\n').first.split(' · ');
  final title = fields.skip(2).join(' · ').trim();
  return title.isEmpty ? null : title;
}

String momentAmount(int cents) =>
    '¥${cents ~/ 100}.${(cents % 100).toString().padLeft(2, '0')}';

bool matchesMoment(
  Map<String, dynamic> row,
  MomentKind selected,
  String query,
) {
  final kind = MomentKind.of(row);
  if (selected != MomentKind.all && selected != kind) return false;
  final term = query.trim().toLowerCase();
  if (term.isEmpty) return true;
  // Keep drafts, internal identifiers and attachment data out of the index.
  return [
    kind.label,
    if (kind == MomentKind.diary) row['title'] else row['body'],
    row['subject'],
    row['place'],
    row['starts'],
    if (row['temperature'] case final num t) '体温 $t ℃',
    if (row['cents'] case final int cents) '支出 ${momentAmount(cents)}',
    if (row['shopping'] case final Map items) ...items.keys,
    if (row['photo'] != null) '照片',
    if (row['video'] != null) '视频',
  ].any((v) => v != null && v.toString().toLowerCase().contains(term));
}

String? relativeMomentDay(DateTime? day, DateTime now) {
  if (day == null) return null;
  if (DateUtils.isSameDay(day, now)) return '今天';
  if (DateUtils.isSameDay(day, DateTime(now.year, now.month, now.day - 1))) {
    return '昨天';
  }
  if (DateUtils.isSameDay(day, DateTime(now.year, now.month, now.day + 1))) {
    return '明天';
  }
  return null;
}

String _dateLabel(DateTime? day, DateTime today) {
  if (day == null) return '所有日期';
  return relativeMomentDay(day, today) ??
      (day.year == today.year
          ? '${day.month}月${day.day}日'
          : '${day.year}/${day.month}/${day.day}');
}

enum MomentSharing {
  all('全部记录', Icons.layers_outlined),
  sent('我分享的', Icons.ios_share_rounded),
  received('家人分享', Icons.people_outline_rounded);

  const MomentSharing(this.label, this.icon);
  final String label;
  final IconData icon;
}

class MomentPicker extends StatelessWidget {
  const MomentPicker({
    super.key,
    required this.selected,
    required this.day,
    required this.onSelect,
    required this.onDay,
    this.sharing = MomentSharing.all,
    this.onSharing,
    this.childFilter,
  });
  final Widget? childFilter;
  final MomentSharing sharing;
  final ValueChanged<MomentSharing>? onSharing;
  final MomentKind selected;
  final DateTime? day;
  final ValueChanged<MomentKind>? onSelect;
  final ValueChanged<DateTime?>? onDay;

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final byCategory = selected != MomentKind.all;
    final byDate = !DateUtils.isSameDay(day, now);
    final bySharing = sharing != MomentSharing.all;
    const divider = SizedBox(
      height: 20,
      width: 1,
      child: ColoredBox(color: Leaf.line),
    );
    return Card(
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(17),
        side: const BorderSide(color: Leaf.line),
      ),
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: Row(
          children: [
            MomentFilterButton(
              key: const ValueKey('filter-date'),
              tooltip: '按日期',
              label: _dateLabel(day, now),
              highlighted: byDate,
              onTap: onDay == null
                  ? null
                  : () async {
                      // A null route result means dismissal. A null day means all dates.
                      final result = await _filterSheet<({DateTime? day})>(
                        context,
                        '选择日期',
                        _DayChoices(day: day),
                      );
                      if (context.mounted && result != null) onDay!(result.day);
                    },
            ),
            divider,
            MomentFilterButton(
              key: const ValueKey('filter-category'),
              tooltip: '按分类',
              label: byCategory ? selected.label : '全部分类',
              highlighted: byCategory,
              onTap: onSelect == null
                  ? null
                  : () async {
                      final result = await _filterSheet<MomentKind>(
                        context,
                        '选择分类',
                        _CategoryChoices(selected: selected),
                      );
                      if (context.mounted && result != null) onSelect!(result);
                    },
            ),
            divider,
            childFilter ??
                MomentFilterButton(
                  key: const ValueKey('filter-sharing'),
                  tooltip: '按分享范围',
                  label: bySharing ? sharing.label : '分享范围',
                  highlighted: bySharing,
                  onTap: onSharing == null
                      ? null
                      : () async {
                          final result = await _filterSheet<MomentSharing>(
                            context,
                            '分享范围',
                            _SharingChoices(selected: sharing),
                          );
                          if (context.mounted && result != null) {
                            onSharing!(result);
                          }
                        },
                ),
          ],
        ),
      ),
    );
  }
}

class MomentFilterButton extends StatelessWidget {
  const MomentFilterButton({
    super.key,
    required this.tooltip,
    this.icon,
    required this.label,
    required this.highlighted,
    required this.onTap,
    this.expanded = false,
  });
  final String tooltip, label;
  final IconData? icon;
  final bool highlighted, expanded;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Expanded(
    child: Tooltip(
      message: tooltip,
      child: Material(
        color: highlighted ? Leaf.mint : Colors.transparent,
        borderRadius: BorderRadius.circular(13),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (icon != null) ...[
                    Icon(icon, size: 18, color: Leaf.green),
                    const SizedBox(width: 8),
                  ],
                  Flexible(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        label,
                        maxLines: 1,
                        style: Leaf.title.copyWith(
                          fontSize: icon == null ? 15 : 16,
                          fontWeight: FontWeight.w600,
                          color: highlighted ? Leaf.green : Leaf.ink,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 5),
                  Icon(
                    expanded
                        ? Icons.keyboard_arrow_up_rounded
                        : Icons.keyboard_arrow_down_rounded,
                    size: 18,
                    color: Leaf.soft,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

Future<T?> _filterSheet<T>(BuildContext context, String title, Widget body) =>
    showModalBottomSheet<T>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      builder: (sheet) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(18, 0, 18, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      style: Leaf.title.copyWith(fontSize: 21),
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.pop(sheet),
                    icon: const Icon(Icons.close_rounded, color: Leaf.soft),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              body,
            ],
          ),
        ),
      ),
    );

class _SharingChoices extends StatelessWidget {
  const _SharingChoices({required this.selected});
  final MomentSharing selected;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      for (final option in MomentSharing.values)
        ListTile(
          key: ValueKey('sharing-${option.name}'),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
          selected: option == selected,
          selectedTileColor: Leaf.mint,
          selectedColor: Leaf.green,
          leading: Icon(option.icon),
          title: Text(option.label),
          trailing: option == selected ? const Icon(Icons.check_rounded) : null,
          onTap: () => Navigator.pop(context, option),
        ),
    ],
  );
}

class _DayChoices extends StatelessWidget {
  const _DayChoices({required this.day});
  final DateTime? day;

  @override
  Widget build(BuildContext context) {
    final today = DateUtils.dateOnly(DateTime.now());
    final yesterday = DateTime(today.year, today.month, today.day - 1);
    void choose(DateTime? value) => Navigator.pop(context, (day: value));
    Widget shortcut(String key, String label, DateTime? value) {
      final selected = DateUtils.isSameDay(value, day);
      return Expanded(
        child: Semantics(
          selected: selected,
          child: TextButton(
            key: ValueKey('date-$key'),
            style: TextButton.styleFrom(
              backgroundColor: selected ? Leaf.green : Leaf.canvas,
              foregroundColor: selected ? Colors.white : Leaf.ink,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(13),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 8),
            ),
            onPressed: () => choose(value),
            child: FittedBox(fit: BoxFit.scaleDown, child: Text(label)),
          ),
        ),
      );
    }

    return Column(
      children: [
        Row(
          children: [
            shortcut('today', '今天', today),
            const SizedBox(width: 8),
            shortcut('yesterday', '昨天', yesterday),
            const SizedBox(width: 8),
            shortcut('all', '所有日期', null),
          ],
        ),
        const SizedBox(height: 8),
        CalendarDatePicker(
          initialDate: day,
          currentDate: today,
          firstDate: DateTime(1),
          lastDate: DateTime(9999, 12, 31),
          onDateChanged: choose,
        ),
      ],
    );
  }
}

class _CategoryChoices extends StatelessWidget {
  const _CategoryChoices({required this.selected});
  final MomentKind selected;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth;
      final twoColumns =
          width >=
          2 * (MediaQuery.textScalerOf(context).scale(15) * 4 + 88) + 10;
      return Wrap(
        spacing: 10,
        runSpacing: 10,
        children: [
          for (final kind in MomentKind.values)
            SizedBox(
              width: kind == MomentKind.all || !twoColumns
                  ? width
                  : (width - 10) / 2,
              child: _choice(context, kind),
            ),
        ],
      );
    },
  );

  Widget _choice(BuildContext context, MomentKind kind) {
    final checked = selected == kind;
    return Semantics(
      selected: checked,
      button: true,
      child: Material(
        color: checked ? Leaf.mint : Colors.white,
        shape: RoundedRectangleBorder(
          side: BorderSide(color: checked ? Leaf.green : Leaf.line),
          borderRadius: BorderRadius.circular(15),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: ValueKey('moment-${kind.name}'),
          onTap: () => Navigator.pop(context, kind),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 11),
            child: Row(
              children: [
                Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: checked ? Leaf.green : kind.tint,
                    borderRadius: BorderRadius.circular(11),
                  ),
                  child: Icon(
                    kind.icon,
                    size: 19,
                    color: checked ? Colors.white : kind.tone,
                  ),
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    kind == MomentKind.all ? '全部分类' : kind.label,
                    style: Leaf.title.copyWith(
                      fontSize: 15,
                      fontWeight: checked ? FontWeight.w700 : FontWeight.w500,
                      color: checked ? Leaf.green : Leaf.ink,
                    ),
                  ),
                ),
                if (checked)
                  const Icon(Icons.check_rounded, size: 19, color: Leaf.green),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

Future<MomentKind?> showMomentMenu(BuildContext context) =>
    showModalBottomSheet<MomentKind>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  const Expanded(child: Text('新建', style: Leaf.title)),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.pop(ctx),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              MomentGrid(
                options: MomentKind.values
                    .where((k) => k != MomentKind.all)
                    .toList(),
                onSelect: (k) => Navigator.pop(ctx, k),
              ),
            ],
          ),
        ),
      ),
    );

class MomentGrid extends StatelessWidget {
  const MomentGrid({super.key, required this.options, required this.onSelect});
  final List<MomentKind> options;
  final ValueChanged<MomentKind>? onSelect;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, size) {
      final cell = MediaQuery.textScalerOf(context).scale(13) * 5 + 3;
      final preferred = options.length == 10 && size.maxWidth >= cell * 5
          ? 5
          : 4;
      final columns = size.maxWidth >= preferred * cell
          ? preferred
          : size.maxWidth >= 3 * cell
          ? 3
          : 2;
      return Wrap(
        runSpacing: 10,
        children: [
          for (final kind in options)
            SizedBox(width: size.maxWidth / columns, child: _tile(kind)),
        ],
      );
    },
  );

  Widget _tile(MomentKind kind) {
    return Semantics(
      button: true,
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          key: ValueKey('create-${kind.name}'),
          borderRadius: BorderRadius.circular(14),
          onTap: onSelect == null ? null : () => onSelect!(kind),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Column(
              children: [
                Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: kind.tint,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(kind.icon, color: kind.tone, size: 20),
                ),
                const SizedBox(height: 5),
                Text(
                  kind == MomentKind.album ? '照片或视频' : kind.label,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: Leaf.ink,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Only personal, currently visible readings contribute to the summary.
class TemperatureTrend extends StatelessWidget {
  const TemperatureTrend(this.samples, {super.key});
  final List<double> samples;
  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('我的体温 · 最近 ${samples.length} 次', style: Leaf.caption),
          const SizedBox(height: 6),
          Text('最新 ${samples.last.toStringAsFixed(1)} ℃', style: Leaf.title),
          if (samples.length > 1) ...[
            const SizedBox(height: 12),
            SizedBox(
              height: 72,
              width: double.infinity,
              child: Semantics(
                label: '体温从早到晚，${samples.join('，')} 摄氏度',
                child: CustomPaint(painter: _TrendPainter(samples)),
              ),
            ),
            const SizedBox(height: 6),
            const Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('较早', style: Leaf.caption),
                Text('最近', style: Leaf.caption),
              ],
            ),
          ],
        ],
      ),
    ),
  );
}

class _TrendPainter extends CustomPainter {
  _TrendPainter(this.values);
  final List<double> values;

  @override
  void paint(Canvas canvas, Size size) {
    final low = values.reduce((a, b) => a < b ? a : b).floorToDouble();
    final high = values.reduce((a, b) => a > b ? a : b).ceilToDouble();
    final range = (high - low).clamp(1.0, double.infinity);
    final paint = Paint()
      ..strokeWidth = 1
      ..color = Leaf.line;
    for (final ratio in [0.0, 0.5, 1.0]) {
      final y = 6 + (size.height - 12) * ratio;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
    }
    paint
      ..color = MomentKind.health.tone
      ..strokeWidth = 2.5;
    Offset? last;
    for (var i = 0; i < values.length; i++) {
      final point = Offset(
        6 + i * (size.width - 12) / (values.length - 1),
        size.height - 6 - (values[i] - low) / range * (size.height - 12),
      );
      if (last != null) canvas.drawLine(last, point, paint);
      canvas.drawCircle(point, 4, paint);
      last = point;
    }
  }

  @override
  bool shouldRepaint(_TrendPainter old) => old.values != values;
}

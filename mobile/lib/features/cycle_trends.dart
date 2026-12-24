import 'cycle_privacy.dart';

import 'package:material_ui/material_ui.dart';

import 'identity/data/identity_repository.dart';

DateTime _day(String date) => DateTime.parse('${date}T00:00:00Z');
String _date(DateTime date) => date.toIso8601String().substring(0, 10);

({List<String> observed, String? estimate}) cycleTrend(
  List<PeriodDates> rows,
  CycleLog log,
) {
  final observed = <String>[], usable = <int>[];
  final gaps = log.days.keys.where((d) => log.days[d]![6] == '漏记');
  for (var i = 1; i < rows.length; i++) {
    final start = rows[i].$1, next = rows[i - 1].$1;
    final days = _day(next).difference(_day(start)).inDays;
    final missed = gaps.any(
      (d) => d.compareTo(start) > 0 && d.compareTo(next) <= 0,
    );
    observed.add('$start → $next · $days 天${missed ? "（有漏记，不计入估算）" : ""}');
    if (!missed && usable.length < 6) usable.add(days);
  }
  String? estimate;
  if (log.predict &&
      usable.length >= 2 &&
      !gaps.any((d) => d.compareTo(rows.first.$1) > 0)) {
    usable.sort();
    final last = _day(rows.first.$1);
    String offset(int n) => _date(last.add(Duration(days: n)));
    estimate = '${offset(usable.first)} 至 ${offset(usable.last)}';
  }
  return (observed: observed, estimate: estimate);
}

class CycleTrends extends StatefulWidget {
  const CycleTrends(
    this.repo,
    this.owner,
    this.revision,
    this.rows,
    this.enabled,
    this.fill, {
    super.key,
  });
  final IdentityRepository repo;
  final String owner;
  final int revision;
  final List<PeriodDates> rows;
  final bool enabled;
  final void Function(String, bool) fill;
  @override
  State<CycleTrends> createState() => _CycleTrendsState();
}

class _CycleTrendsState extends State<CycleTrends> {
  static const labels = ['日期', '流量', '疼痛', '体温（℃）', '分泌物', '情绪', '试纸', '来源'];
  final fields = [
    for (final label in labels)
      TextEditingController(text: label == '来源' ? '本人手记' : ''),
  ];
  CycleLog? log;
  String? editing, removing, error;
  bool busy = false, missed = false, failed = false;
  final editor = GlobalKey();
  String? selected;
  String? recovery;
  Future<void> disable() async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await widget.repo.disableForecast(
        widget.owner,
        widget.revision,
        active: () => mounted,
      );
      if (mounted) setState(() => recovery = '预测已关闭，观察原值未改动');
    } catch (_) {
      if (mounted) setState(() => recovery = '关闭未核实，请重试');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  void initState() {
    super.initState();
    save();
  }

  @override
  void dispose() {
    for (final c in fields) {
      c.dispose();
    }
    super.dispose();
  }

  void draft([String? date]) {
    editing = date;
    removing = error = null;
    final values = date == null ? null : log!.days[date];
    missed = values?[6] == '漏记';
    fields.first.text = date ?? '';
    for (var i = 1; i < fields.length; i++) {
      fields[i].text = values == null
          ? (i == 7 ? '本人手记' : '')
          : values[i == 7 ? 7 : i - 1];
    }
  }

  Future<void> save({Map<String, List<String>>? days, bool? predict}) async {
    if (busy) return;
    setState(() {
      busy = true;
      failed = false;
    });
    try {
      final value = await widget.repo.cycleLog(
        widget.owner,
        widget.revision,
        active: () => mounted,
        expected: log,
        days: days,
        predict: predict,
      );
      if (mounted) {
        setState(() {
          log = value;
          if (predict == null) draft();
        });
      }
    } on PeriodInputError catch (e) {
      if (mounted) {
        setState(() {
          if (days == null) {
            failed = true;
          } else {
            error = e.message;
          }
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          failed = true;
          log = null;
        });
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void submit() {
    final date = fields.first.text.trim();
    final days = {...log!.days}..remove(editing);
    if (days.containsKey(date)) {
      setState(() => error = '这天已有记录，请直接更正');
      return;
    }
    days[date] = [
      for (final field in fields.skip(1).take(6)) field.text.trim(),
      missed ? '漏记' : '',
      fields.last.text.trim(),
    ];
    save(days: days);
  }

  @override
  Widget build(BuildContext context) {
    if (failed) {
      return Column(
        children: [
          TextButton(
            onPressed: busy ? null : save,
            child: const Text('观察或预测未核实，点此重读'),
          ),
          TextButton(
            onPressed: busy ? null : disable,
            child: const Text('单独关闭预测'),
          ),
          if (recovery != null) Text(recovery!),
        ],
      );
    }
    final data = log;
    if (data == null) return const LinearProgressIndicator();
    final trend = cycleTrend(widget.rows, data);
    final dates = data.days.keys.toList()..sort((a, b) => b.compareTo(a));
    final ready = widget.enabled && !busy;
    final starts = {for (final row in widget.rows) row.$1};
    final ends = {
      for (final row in widget.rows)
        if (row.$2.isNotEmpty) row.$2,
    };
    final days = {...starts, ...ends, ...dates};
    final picked = selected;
    final values = data.days[picked];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Divider(),
        Text('个人日历 · 实记趋势', style: Theme.of(context).textTheme.titleMedium),
        const Text('周期来源为本人手填。按两次开始日算间隔，漏记可能拉长间隔。观察独立保留，空项不代表零。'),
        if (trend.observed.isEmpty) const Text('再记一次开始日后可对照间隔'),
        for (final line in trend.observed) Text(line),
        const Divider(),
        Text('下次开始日估算 · ${data.predict ? "已开启" : "已关闭"}'),
        const Text(
          '最近至多 6 个未标漏记的间隔，取最短和最长天数加到最后开始日。至少需 2 个间隔，最后开始日后有漏记则留空。不规律或漏记会影响估算，范围可能已过。不可用于诊断、避孕或决定是否就医。',
        ),
        if (data.predict)
          Text(
            trend.estimate == null ? '资料不足，暂无估算' : '估算范围 · ${trend.estimate}',
          ),
        TextButton(
          onPressed: ready ? () => save(predict: !data.predict) : null,
          child: Text(data.predict ? '关闭预测' : '开启预测'),
        ),
        const Divider(),
        if (removing == null) ...[
          const Text('选日回查或补记 · 圆点表示实记起止日或观察。切换日期会替换未保存的观察草稿。'),
          IgnorePointer(
            ignoring: !ready,
            child: CalendarDatePicker(
              firstDate: DateTime(1),
              lastDate: DateTime.now(),
              initialDate: null,
              dayBuilder: (context, details) {
                final d = _date(details.day);
                return Stack(
                  key: ValueKey('diary$d'),
                  alignment: Alignment.center,
                  children: [
                    details.child,
                    if (days.contains(d))
                      Positioned(
                        bottom: 1,
                        child: Icon(
                          Icons.circle,
                          size: 7,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                      ),
                  ],
                );
              },
              onDateChanged: (value) => setState(() {
                final d = _date(value);
                selected = d;
                draft(data.days.containsKey(d) ? d : null);
                fields.first.text = d;
              }),
            ),
          ),
          if (picked != null) ...[
            Text(
              '$picked · ${starts.contains(picked) ? "实记开始日 " : ""}${ends.contains(picked) ? "实记结束日 " : ""}${values == null ? "未记观察" : "实记观察"}',
            ),
            if (values != null)
              Text(
                [
                  for (var i = 0; i < 6; i++)
                    '${labels[i + 1]} ${values[i].isEmpty ? "未记" : values[i]}',
                ].join(' · '),
              ),
            Wrap(
              children: [
                for (final start in [true, false])
                  TextButton(
                    onPressed: ready ? () => widget.fill(picked, start) : null,
                    child: Text(start ? '填入开始日' : '填入结束日'),
                  ),
              ],
            ),
          ],
        ],
        Text('每日观察 · 仅本人本机', key: editor),
        if (removing != null) ...[
          Text('删除 $removing 的全部观察和漏记标记？'),
          TextButton(
            onPressed: ready
                ? () => save(days: {...data.days}..remove(removing))
                : null,
            child: const Text('确认删除观察'),
          ),
          TextButton(
            onPressed: ready ? () => setState(draft) : null,
            child: const Text('取消删除观察'),
          ),
        ] else ...[
          for (var i = 0; i < fields.length; i++)
            TextField(
              key: ValueKey('cycle$i'),
              controller: fields[i],
              enabled: ready,
              autocorrect: false,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              decoration: InputDecoration(
                labelText: labels[i],
                hintText: i == 0 ? 'YYYY-MM-DD' : null,
              ),
            ),
          TextButton(
            onPressed: ready ? () => setState(() => missed = !missed) : null,
            child: Text(missed ? '已标漏记 · 点此取消' : '标记漏记'),
          ),
          const Text('在漏记时段任选一天标记，排除上一次开始日之后到下一次开始日（含）这段间隔。可只标漏记。'),
          if (error != null) Text(error!),
          FilledButton(
            onPressed: ready ? submit : null,
            child: Text(editing == null ? '保存观察' : '保存观察更正'),
          ),
          if (editing != null)
            TextButton(
              onPressed: ready ? () => setState(draft) : null,
              child: const Text('取消观察更正'),
            ),
        ],
        for (final date in dates) ...[
          const Divider(),
          Text(
            [
              date,
              for (var i = 0; i < 6; i++)
                if (data.days[date]![i].isNotEmpty)
                  '${labels[i + 1]} ${data.days[date]![i]}',
              if (data.days[date]![6].isNotEmpty) '漏记',
              '来源 ${data.days[date]!.last}',
            ].join(' · '),
          ),
          if (removing == null)
            Wrap(
              children: [
                for (final edit in [true, false])
                  TextButton(
                    onPressed: !ready
                        ? null
                        : () {
                            setState(() {
                              if (edit) {
                                draft(date);
                              } else {
                                removing = date;
                              }
                            });
                            Scrollable.ensureVisible(editor.currentContext!);
                          },
                    child: Text(edit ? '更正观察' : '删除观察'),
                  ),
              ],
            ),
        ],
        CyclePrivacy(
          widget.repo,
          widget.owner,
          widget.revision,
          widget.rows,
          data,
          ready,
        ),
      ],
    );
  }
}

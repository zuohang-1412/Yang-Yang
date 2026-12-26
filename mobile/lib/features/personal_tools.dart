import "health_profiles.dart";
import 'recovery.dart';
import 'meal_favorites.dart';
import 'family_preparation.dart';
import 'week_guide.dart';
import 'preparation_folder.dart';
import 'health_calendar.dart';

import 'package:material_ui/material_ui.dart';

import 'cycle_trends.dart';

import 'check_calendar.dart';
import 'baby_letters.dart';
import 'pause_review.dart';
import 'identity/data/identity_repository.dart';

class PersonalTools extends StatelessWidget {
  const PersonalTools(this.owner, this.repository, {super.key});
  final String owner;
  final IdentityRepository repository;

  Widget get page => _ToolsPage(this);

  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
    icon: const Icon(Icons.lock_outline),
    label: const Text('小家 · 个人工具'),
    onPressed: () =>
        Navigator.of(context)
            .push(MaterialPageRoute<void>(builder: (_) => page)),
  );
}

class _ToolsPage extends StatefulWidget {
  const _ToolsPage(this.entry);
  final PersonalTools entry;
  @override
  State<_ToolsPage> createState() => _ToolsState();
}

class _ToolsState extends State<_ToolsPage> with WidgetsBindingObserver {
  final revision = IdentityRepository.sessionRevision.value;
  final signals = Listenable.merge([
    IdentityRepository.sessionRevision,
    IdentityRepository.receiptScope,
  ]);
  PersonalStage? stage;
  bool reminder = false;
  List<PeriodDates> rows = [];
  TimerKind kind = TimerKind.movement;
  final editor = GlobalKey();
  final start = TextEditingController(), end = TextEditingController();
  PeriodDates? editing, removing;
  String? error;
  void clearDraft() {
    start.clear();
    end.clear();
    editing = removing = null;
    error = null;
  }

  bool pickingReport = false;
  Future<bool> Function()? resumeReport;

  Future<void> protectReport(
    Future<void> Function() pick,
    Future<bool> Function() resume,
  ) async {
    if (busy || locked || pickingReport) return;
    setState(() => pickingReport = true);
    try {
      await pick();
    } finally {
      if (mounted) {
        setState(() {
          pickingReport = false;
          if (!locked &&
              (stage == PersonalStage.preparing ||
                  stage == PersonalStage.pregnant)) {
            resumeReport = resume;
          }
        });
      }
    }
  }

  Future<void> uncover() async {
    final check = resumeReport;
    if (check == null ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    final valid = await check();
    if (!mounted || locked) return;
    if (!valid) {
      lock();
      return;
    }
    setState(() => resumeReport = null);
  }

  bool busy = false, locked = false, failed = false;

  @override
  void initState() {
    super.initState();
    signals.addListener(lock);
    WidgetsBinding.instance.addObserver(this);
    update();
  }

  void lock() => setState(() {
    pickingReport = false;
    resumeReport = null;
    locked = true;
    rows = [];
    clearDraft();
    stage = null;
  });

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!pickingReport && state != AppLifecycleState.resumed) lock();
  }

  @override
  void dispose() {
    signals.removeListener(lock);
    WidgetsBinding.instance.removeObserver(this);
    start.dispose();
    end.dispose();
    super.dispose();
  }

  Future<void> update([
    PersonalStage? choice,
    List<PeriodDates>? changes,
    TimerKind? selected,
  ]) async {
    if (busy || locked || pickingReport || resumeReport != null) return;
    setState(() {
      busy = true;
      failed = false;
    });
    try {
      final entry = widget.entry;
      final value = changes != null
          ? stage!
          : await entry.repository.personalStage(
              entry.owner,
              revision,
              select: choice,
            );
      if (!mounted || locked) return;
      final prompt =
          value == PersonalStage.pregnant &&
          await entry.repository.letterReminder(
            entry.owner,
            revision,
            active: () => mounted && !locked,
          );
      if (!mounted || locked) return;
      final current = selected ?? kind;
      final records =
          value == PersonalStage.period || value == PersonalStage.pregnant
          ? await entry.repository.periods(
              entry.owner,
              revision,
              timer: value == PersonalStage.pregnant ? current : null,
              active: () => mounted && !locked,
              expected: rows,
              replacement: changes,
            )
          : <PeriodDates>[];
      if (mounted && !locked) {
        setState(() {
          reminder = prompt;
          kind = current;
          stage = value;
          rows = records;
          clearDraft();
        });
      }
    } on PeriodInputError catch (e) {
      if (mounted && !locked) setState(() => error = e.message);
    } catch (_) {
      if (mounted) {
        setState(() {
          failed = true;
          stage = null;
        });
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('个人工具')),
    body: shield(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,

          children: [
            if (locked)
              const Text('请返回后重新打开个人工具')
            else if (failed) ...[
              const Text('无法确认保存状态，请重新读取后核对'),
              OutlinedButton(onPressed: update, child: const Text('重新读取')),
            ] else if (stage == null)
              const Center(child: CircularProgressIndicator())
            else ...[
              OutlinedButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => HealthProfiles(
                      widget.entry.owner,
                      widget.entry.repository,
                    ),
                  ),
                ),
                child: const Text("按人管理健康档案"),
              ),
              Text(switch (stage!) {
                PersonalStage.recovery => '当前入口 · 产后恢复',
                PersonalStage.period => '当前入口 · 经期记录',
                PersonalStage.off => '入口已关闭',
                PersonalStage.preparing => '当前入口 · 备孕',
                PersonalStage.pregnant => '当前入口 · 孕期',
              }, style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 12),
              const Text('仅保存在这台设备的本人账号下。随时可以切换或暂停，无需说明原因。'),
              const SizedBox(height: 8),
              const Text('不会通知家人、创建孩子档案或开启健康共享。选择仅用于显示入口，不作健康判断。'),
              const SizedBox(height: 24),
              if (stage != PersonalStage.recovery)
                TextButton(
                  onPressed: busy ? null : () => update(PersonalStage.recovery),
                  child: const Text('产后恢复与陪护'),
                )
              else
                Recovery(
                  widget.entry.owner,
                  widget.entry.repository,
                  revision,
                  () => mounted && !locked && !busy,
                ),
              MealFavorites(
                widget.entry.owner,
                widget.entry.repository,
                stage!,
                () => mounted && !locked && !busy,
                key: ValueKey(('favorites', stage)),
              ),
              HealthCalendar(
                widget.entry.repository,
                widget.entry.owner,
                revision,
                key: ValueKey(('health', stage)),
                enabled: !busy,
                active: () => mounted && !locked && !busy,
              ),
              if (stage != PersonalStage.off)
                const Text(
                  '停用生育提醒可点下方「暂停并关闭入口」。周期、孕检、恢复和书信提醒会关闭，记录保留，长期日历仍可用。',
                ),
              for (final item in [
                PersonalStage.preparing,
                PersonalStage.pregnant,
              ])
                if (stage != item)
                  OutlinedButton(
                    onPressed: busy ? null : () => update(item),
                    child: Text(
                      item == PersonalStage.preparing ? '选择备孕' : '选择孕期',
                    ),
                  ),
              if (stage != PersonalStage.period)
                OutlinedButton(
                  onPressed: busy ? null : () => update(PersonalStage.period),
                  child: const Text('启用个人经期记录'),
                ),
              if (stage != PersonalStage.off)
                TextButton(
                  onPressed: busy ? null : () => update(PersonalStage.off),
                  child: const Text('暂停并关闭入口'),
                ),
              if (stage == PersonalStage.off)
                PauseReview(
                  widget.entry.repository,
                  widget.entry.owner,
                  revision,
                  enabled: !busy,
                ),
              if (stage == PersonalStage.pregnant)
                const Text('切换或暂停会关闭检查和书信回看提醒，保留原信。'),
              if (stage == PersonalStage.pregnant || stage == PersonalStage.off)
                CheckDates(
                  widget.entry.repository,
                  widget.entry.owner,
                  revision,
                  key: ValueKey(('checks', stage)),
                  history: stage == PersonalStage.off,
                  enabled: !busy,
                ),
              if (stage == PersonalStage.preparing ||
                  stage == PersonalStage.pregnant)
                PreparationPanel(
                  widget.entry.repository,
                  widget.entry.owner,
                  revision,
                  () => mounted && !locked && !busy,
                  protectReport,
                  key: ValueKey(('folder', stage)),
                  report: stage == PersonalStage.pregnant,
                ),
              if (stage == PersonalStage.pregnant)
                FamilyPreparation(
                  widget.entry.owner,
                  widget.entry.repository,
                  () => mounted && !locked && !busy,
                ),
              BabyLetters(
                key: ValueKey(stage),
                repository: widget.entry.repository,
                owner: widget.entry.owner,
                revision: revision,
                pregnant: stage == PersonalStage.pregnant,
                reminder: reminder,
                enabled: !busy,
                active: () => mounted && !locked && !busy,
                onReminder: (v) => setState(() => reminder = v),
              ),
              if (stage == PersonalStage.pregnant) ...[
                WeekGuide(
                  widget.entry.repository,
                  widget.entry.owner,
                  revision,
                  enabled: !busy,
                  active: () => mounted && !locked && !busy,
                ),
                const Text(
                  '本人手动计时 · 北京时间（UTC+8）\n切换、暂停或退出只保留已记时间，不会自动结束。设备时钟改变后请核对。仅本机保存，不备份，不提供诊断或就医判断。',
                ),
                Wrap(
                  children: [
                    for (final item in TimerKind.values)
                      ChoiceChip(
                        label: Text(item.label),
                        selected: item == kind,
                        onSelected: busy || item == kind
                            ? null
                            : (_) => update(null, null, item),
                      ),
                  ],
                ),
                Text('${kind.label}计时', key: editor),
                if (removing case final row?) ...[
                  Text('撤销 ${row.$1} 的${kind.label}记录？撤销后无法恢复。'),
                  TextButton(
                    onPressed: busy
                        ? null
                        : () => update(
                            null,
                            rows.where((r) => r != row).toList(),
                          ),
                    child: const Text('确认撤销'),
                  ),
                  TextButton(
                    onPressed: busy ? null : () => setState(clearDraft),
                    child: const Text('取消'),
                  ),
                ] else if (editing != null) ...[
                  for (final field in [(start, '开始时间'), (end, '结束时间（留空为未结束）')])
                    TextField(
                      controller: field.$1,
                      enabled: !busy,
                      autocorrect: false,
                      enableSuggestions: false,
                      enableIMEPersonalizedLearning: false,
                      decoration: InputDecoration(
                        labelText: field.$2,
                        hintText: 'YYYY-MM-DD HH:mm:ss',
                      ),
                    ),
                  if (error != null) Text(error!),
                  FilledButton(
                    onPressed: busy
                        ? null
                        : () => update(null, [
                            ...rows.where((r) => r != editing),
                            (start.text.trim(), end.text.trim()),
                          ]),
                    child: const Text('保存时间'),
                  ),
                  TextButton(
                    onPressed: busy ? null : () => setState(clearDraft),
                    child: const Text('取消更正'),
                  ),
                ] else ...[
                  if (error != null) Text(error!),
                  if (rows.isEmpty || rows.first.$2.isNotEmpty)
                    FilledButton(
                      onPressed: busy
                          ? null
                          : () => update(null, [
                              (timerStamp(DateTime.now()), ''),
                              ...rows,
                            ]),
                      child: Text('开始${kind.label}计时'),
                    )
                  else
                    FilledButton(
                      onPressed: busy
                          ? null
                          : () => update(null, [
                              (rows.first.$1, timerStamp(DateTime.now())),
                              ...rows.skip(1),
                            ]),
                      child: Text('结束${kind.label}计时'),
                    ),
                  if (rows.isEmpty) Text('暂无${kind.label}记录'),
                  for (final row in rows) ...[
                    Text(
                      '${kind.label} · ${row.$1} 至 ${row.$2.isEmpty ? "未结束" : row.$2}',
                    ),
                    if (row.$2.isNotEmpty)
                      Text(
                        '用时 ${DateTime.parse("${row.$2}Z").difference(DateTime.parse("${row.$1}Z")).inSeconds} 秒',
                      ),
                    Wrap(
                      children: [
                        TextButton(
                          onPressed: busy
                              ? null
                              : () {
                                  setState(() {
                                    clearDraft();
                                    editing = row;
                                    start.text = row.$1;
                                    end.text = row.$2;
                                  });
                                  Scrollable.ensureVisible(
                                    editor.currentContext!,
                                  );
                                },
                          child: const Text('更正或补记时间'),
                        ),
                        TextButton(
                          onPressed: busy
                              ? null
                              : () {
                                  setState(() {
                                    clearDraft();
                                    removing = row;
                                  });
                                  Scrollable.ensureVisible(
                                    editor.currentContext!,
                                  );
                                },
                          child: const Text('撤销记录'),
                        ),
                      ],
                    ),
                  ],
                ],
              ],
              if (stage == PersonalStage.period) ...[
                Text('仅本人实记。切换或暂停会保留记录，重新启用后可查看。不会同步或备份。', key: editor),
                if (removing case final row?) ...[
                  Text('删除 ${row.$1} 的记录？删除后无法恢复。'),
                  TextButton(
                    onPressed: busy
                        ? null
                        : () => update(
                            null,
                            rows.where((r) => r != row).toList(),
                          ),
                    child: const Text('确认删除'),
                  ),
                  TextButton(
                    onPressed: busy ? null : () => setState(clearDraft),
                    child: const Text('取消'),
                  ),
                ] else ...[
                  for (final field in [(start, '开始日'), (end, '结束日（可后补）')])
                    TextField(
                      controller: field.$1,
                      enabled: !busy,
                      autocorrect: false,
                      enableSuggestions: false,
                      enableIMEPersonalizedLearning: false,
                      decoration: InputDecoration(
                        labelText: field.$2,
                        hintText: 'YYYY-MM-DD',
                      ),
                    ),
                  if (error != null) Text(error!),
                  FilledButton(
                    onPressed: busy
                        ? null
                        : () => update(null, [
                            ...rows.where((r) => r != editing),
                            (start.text.trim(), end.text.trim()),
                          ]),
                    child: Text(editing == null ? '保存记录' : '保存更正'),
                  ),
                  if (editing != null)
                    TextButton(
                      onPressed: busy ? null : () => setState(clearDraft),
                      child: const Text('取消更正'),
                    ),
                  if (rows.isEmpty) const Text('暂无记录'),
                  for (final row in rows) ...[
                    Text('${row.$1} 至 ${row.$2.isEmpty ? "未填结束日" : row.$2}'),
                    Wrap(
                      children: [
                        TextButton(
                          onPressed: busy
                              ? null
                              : () {
                                  setState(() {
                                    editing = row;
                                    start.text = row.$1;
                                    end.text = row.$2;
                                    error = null;
                                  });
                                  Scrollable.ensureVisible(
                                    editor.currentContext!,
                                  );
                                },
                          child: const Text('更正或补记结束'),
                        ),
                        TextButton(
                          onPressed: busy
                              ? null
                              : () => setState(() {
                                  clearDraft();
                                  removing = row;
                                }),
                          child: const Text('删除记录'),
                        ),
                      ],
                    ),
                  ],
                ],
                CycleTrends(
                  widget.entry.repository,
                  widget.entry.owner,
                  revision,
                  rows,
                  !busy && removing == null,
                  (date, isStart) {
                    setState(() {
                      if (isStart) {
                        start.text = date;
                      } else {
                        end.text = date;
                      }
                      error = null;
                    });
                    Scrollable.ensureVisible(editor.currentContext!);
                  },
                ),
              ],
            ],
          ],
        ),
      ),
    ),
  );

  Widget shield({required Widget child}) => SafeArea(
    child: Stack(
      children: [
        ExcludeFocus(
          excluding: pickingReport || resumeReport != null,
          child: Offstage(
            offstage: pickingReport || resumeReport != null,
            child: child,
          ),
        ),
        if (resumeReport != null)
          Center(
            child: OutlinedButton(
              onPressed: uncover,
              child: const Text('重新核对并继续填写'),
            ),
          ),
      ],
    ),
  );
}

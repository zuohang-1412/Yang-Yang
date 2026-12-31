import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import 'identity/data/identity_repository.dart';
import 'play_book.dart';

class FamilyActivities extends StatefulWidget {
  const FamilyActivities(this.repo, this.home, {super.key});
  final IdentityRepository repo;
  final String? home;
  @override
  State<FamilyActivities> createState() => _PlayState();
}

class _PlayState extends State<FamilyActivities> with WidgetsBindingObserver {
  final revision = IdentityRepository.sessionRevision.value,
      scope = IdentityRepository.receiptScope.value;
  final day = TextEditingController(
    text: DateTime.now().toString().split(' ').first,
  );
  String owner = '', family = '', message = '';
  String? age, material, interest, person;
  List<LetterChild> all = [];
  List<LetterChild> get people =>
      all.where((c) => c.target.startsWith('$family/')).toList();
  final selected = <String>{}, tags = <String>{};
  PlayBook? book;
  Map<String, dynamic>? retry, duplicate;
  bool busy = false, locked = false, only = false;
  late final Timer timer;
  bool get live =>
      mounted &&
      !locked &&
      revision == IdentityRepository.sessionRevision.value &&
      scope == IdentityRepository.receiptScope.value;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(lock);
    IdentityRepository.receiptScope.addListener(lock);
    timer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (book != null) load(check: true);
    });
    load();
  }

  void lock() {
    if (mounted && !locked) setState(() => locked = true);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) lock();
  }

  @override
  void dispose() {
    timer.cancel();
    day.dispose();
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(lock);
    IdentityRepository.receiptScope.removeListener(lock);
    super.dispose();
  }

  Future<void> load({
    Map<String, dynamic>? change,
    bool check = false,
    String? switchTo,
  }) async {
    if (!live || busy) return;
    setState(() {
      busy = true;
      if (!check) {
        message = '';
        duplicate = null;
      }
      if (switchTo != null) {
        family = switchTo;
        book = null;
        selected.clear();
        person = null;
        retry = null;
      }
    });
    try {
      if (owner.isEmpty) owner = await widget.repo.diaryOwner() ?? '';
      final list = await widget.repo.letterChildren(owner, revision);
      if (!live) return;
      final fresh = list
          .where(
            (c) =>
                widget.home == null || c.target.startsWith('${widget.home}/'),
          )
          .toList();
      if (all.isNotEmpty &&
          (fresh.length != all.length || !fresh.toSet().containsAll(all))) {
        all = [];
        family = '';
        selected.clear();
        person = null;
        duplicate = null;
        retry = null;
        book = null;
        message = '家庭授权有变化，请重新核对后查看原记录';
        return;
      }
      all = fresh;
      if (all.isEmpty) {
        message = '暂无可代管的儿童档案';
        return;
      }
      if (family.isEmpty) family = all.first.target.split('/').first;
      final result = await widget.repo.playBook(
        owner,
        revision,
        family,
        people,
        () => live,
        change: change,
      );
      if (!live) return;
      book = result;
      retry = null;
      if (change != null) {
        message = change.containsKey('mark') ? '收藏已更新' : '已记录实际参与';
      }
    } catch (_) {
      book = null;
      retry = change ?? retry;
      message = '请联网核对账号及儿童授权，写入结果待核对';
    } finally {
      if (live) setState(() => busy = false);
    }
  }

  Iterable<Map<String, dynamic>> get rows =>
      book!.visible(people.map((c) => c.target).toSet());
  void record(Idea p) {
    final d = day.text.trim();
    final date = playDate(d);
    if (selected.isEmpty || date == null || date.isAfter(DateTime.now())) {
      setState(() => message = '请选择参与孩子并填写有效日期，不能晚于今天');
      return;
    }
    final row = {
      'id': const Uuid().v4(),
      'name': p.name,
      'day': d,
      'who': selected.toList(),
    };
    if (rows.any((r) => r['day'] == d && r['name'] == p.name)) {
      setState(() => duplicate = row);
    } else {
      load(change: row);
    }
  }

  Widget choices(
    Iterable<String> options,
    String? value,
    void Function(String?) update,
  ) => Wrap(
    spacing: 6,
    children: [
      for (final v in options)
        ChoiceChip(
          label: Text(v),
          selected: value == v,
          onSelected: (on) => setState(() => update(on ? v : null)),
        ),
    ],
  );
  @override
  Widget build(BuildContext context) {
    final matches = ideas.where(
      (p) =>
          p.matches(age, material, interest) &&
          (!only || book?.marks.contains(p.name) == true),
    );
    final history = book == null
        ? <Map<String, dynamic>>[]
        : rows
              .where(
                (r) =>
                    (person == null || (r['who'] as List).contains(person)) &&
                    ideas
                        .firstWhere((p) => p.name == r['name'])
                        .tags
                        .toSet()
                        .containsAll(tags),
              )
              .toList();
    final totals = <String, int>{};
    for (final r in history) {
      totals.update(r['day'] as String, (v) => v + 1, ifAbsent: () => 1);
    }
    return Scaffold(
      appBar: AppBar(title: const Text('亲子活动库')),
      body: !live
          ? const Center(child: Text('已锁定，请返回重新进入'))
          : SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('仅本人本机 · 按家庭分开，不含其他账号的记录。家长陪同，年龄仅供参考。'),
                  if (message.isNotEmpty) Text(message),
                  if (book == null) ...[
                    if (busy)
                      const LinearProgressIndicator()
                    else
                      FilledButton(
                        onPressed: () => load(change: retry),
                        child: Text(retry == null ? '重新核对' : '核对并重试'),
                      ),
                  ] else if (duplicate != null) ...[
                    Text(
                      "${duplicate!['day']} 已记过「${duplicate!['name']}」，可能是同一场。",
                    ),
                    TextButton(
                      onPressed: () => setState(() => duplicate = null),
                      child: const Text('取消登记'),
                    ),
                    FilledButton(
                      onPressed: busy ? null : () => load(change: duplicate),
                      child: const Text('确实又做了一次'),
                    ),
                  ] else ...[
                    for (final f
                        in all.map((c) => c.target.split('/').first).toSet())
                      ChoiceChip(
                        label: Text(
                          all
                              .firstWhere((c) => c.target.startsWith('$f/'))
                              .label
                              .split(' · ')
                              .first,
                        ),
                        selected: f == family,
                        onSelected: busy ? null : (_) => load(switchTo: f),
                      ),
                    const Text('找活动 · 年龄、材料、兴趣（再点取消）'),
                    choices(ages, age, (v) => age = v),
                    choices(
                      ideas.map((p) => p.material).toSet(),
                      material,
                      (v) => material = v,
                    ),
                    choices(
                      ideas.expand((p) => p.tags).toSet(),
                      interest,
                      (v) => interest = v,
                    ),
                    FilterChip(
                      label: const Text('仅看收藏'),
                      selected: only,
                      onSelected: (v) => setState(() => only = v),
                    ),
                    const Text('实际参与才登记 · 可多选'),
                    for (final c in people)
                      FilterChip(
                        label: Text(c.label.split(' · ').last),
                        selected: selected.contains(c.target),
                        onSelected: (v) => setState(() {
                          if (v) {
                            selected.add(c.target);
                          } else {
                            selected.remove(c.target);
                          }
                        }),
                      ),
                    TextField(
                      controller: day,
                      decoration: const InputDecoration(
                        labelText: '参与日 YYYY-MM-DD',
                      ),
                    ),
                    if (matches.isEmpty) const Text('没有符合条件的活动，请放宽筛选'),
                    for (final p in matches)
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                p.name,
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                              Text(
                                [
                                  ages[p.age],
                                  p.material,
                                  ...p.tags,
                                ].join(' · '),
                              ),
                              Text(p.steps),
                              Wrap(
                                children: [
                                  TextButton(
                                    onPressed: busy
                                        ? null
                                        : () => load(
                                            change: {
                                              'mark': p.name,
                                              'on': !book!.marks.contains(
                                                p.name,
                                              ),
                                            },
                                          ),
                                    child: Text(
                                      '${book!.marks.contains(p.name) ? "取消收藏" : "收藏"} ${p.name}',
                                    ),
                                  ),
                                  TextButton(
                                    onPressed: busy ? null : () => record(p),
                                    child: Text('记一次 ${p.name}'),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    const Divider(),
                    const Text('家庭参与 · 仅本人本机可见记录，按孩子和全部所选标签查找'),
                    Wrap(
                      children: [
                        for (final c in people)
                          ChoiceChip(
                            label: Text('查 ${c.label.split(' · ').last}'),
                            selected: person == c.target,
                            onSelected: (v) =>
                                setState(() => person = v ? c.target : null),
                          ),
                      ],
                    ),
                    Wrap(
                      children: [
                        for (final t in ideas.expand((p) => p.tags).toSet())
                          FilterChip(
                            label: Text('查$t'),
                            selected: tags.contains(t),
                            onSelected: (v) => setState(() {
                              if (v) {
                                tags.add(t);
                              } else {
                                tags.remove(t);
                              }
                            }),
                          ),
                      ],
                    ),
                    if (history.isEmpty) const Text('暂无参与记录'),
                    for (final d
                        in totals.keys.toList()
                          ..sort((a, b) => b.compareTo(a))) ...[
                      Text('$d · 共 ${totals[d]} 场'),
                      for (final r in history.where((r) => r['day'] == d))
                        Text(
                          [
                            r['name'],
                            ...people
                                .where(
                                  (c) => (r['who'] as List).contains(c.target),
                                )
                                .map((c) => c.label.split(' · ').last),
                          ].join(' · '),
                        ),
                    ],
                  ],
                ],
              ),
            ),
    );
  }
}

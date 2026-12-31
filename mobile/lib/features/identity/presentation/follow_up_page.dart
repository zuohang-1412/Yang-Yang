import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../follow_up.dart';
import '../data/identity_repository.dart';

@visibleForTesting
VoidCallback? afterReviewWrite;
@visibleForTesting
VoidCallback? beforeReviewWrite;

class FollowUpPage extends StatefulWidget {
  const FollowUpPage(this.owner, this.repo, {super.key});
  final String owner;
  final IdentityRepository repo;
  @override
  State<FollowUpPage> createState() => _FollowUpPageState();
}

class _FollowUpPageState extends State<FollowUpPage> {
  final revision = IdentityRepository.sessionRevision.value;
  final fields = List.generate(6, (_) => TextEditingController());
  bool busy = false, confirm = false;
  String type = '首购', error = '', draft = '[]', source = '[]';
  String? benefit, verdict, pending;
  int? score;
  ReviewBook? book;
  ReviewEvent? selected;
  bool get active =>
      mounted && revision == IdentityRepository.sessionRevision.value;
  DateTime get today => day(DateTime.now().toIso8601String().split('T').first);
  @override
  void initState() {
    super.initState();
    reset();
    load();
  }

  @override
  void dispose() {
    for (final c in fields) {
      c.dispose();
    }
    super.dispose();
  }

  void reset([ReviewEvent? first, String kind = '首购']) {
    selected = first;
    type = kind;
    for (final c in fields) {
      c.clear();
    }
    fields[4].text = today.toIso8601String().split('T').first;
    benefit = verdict = pending = null;
    score = null;
    error = '';
    confirm = false;
  }

  Future<String> storage(bool share, [String? next]) => widget.repo.reviewData(
    widget.owner,
    revision,
    () => active,
    draft: share,
    expected: share ? draft : source,
    next: next,
  );

  Future<void> load() async {
    setState(() {
      busy = true;
      error = '';
    });
    try {
      final raw = await storage(false);
      final local = ReviewBook(raw, today);
      final copy = await storage(true);
      if (!active) return;
      if (copy != '[]' &&
          !local.events
              .where((e) => e.type == '首购')
              .any(
                (e) => local.events
                    .where(e.matches)
                    .any((last) => local.draft(e, through: last) == copy),
              )) {
        throw const FormatException();
      }
      book = local;
      source = raw;
      draft = copy;
    } catch (_) {
      error = '无法核对本机记录，请检查日期与存储后重试';
    } finally {
      if (active) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  Future<void> save() async {
    if (busy || !active) return;
    final share = pending != null;
    late String next;
    try {
      if (share) {
        next = pending!;
      } else {
        final candidate = ReviewBook(source, today);
        candidate.add(
          ReviewEvent(
            selected?.item ?? fields.take(4).map((c) => c.text.trim()).toList(),
            type,
            fields[4].text.trim(),
            fields[5].text.trim(),
            benefit ?? '',
            score,
            verdict: verdict ?? '',
          ),
        );
        next = candidate.raw;
      }
    } on FormatException catch (e) {
      setState(() {
        error = e.message;
      });
      return;
    }
    if (!confirm) {
      setState(() {
        confirm = true;
        error = '';
      });
      return;
    }
    setState(() {
      busy = true;
    });
    try {
      if (kDebugMode) beforeReviewWrite?.call();
      await storage(share, next);
      if (kDebugMode) afterReviewWrite?.call();
    } catch (_) {
      if (!active) return;
      try {
        if (await storage(share) != next) throw const FormatException();
      } catch (_) {
        if (active) {
          setState(() {
            busy = false;
            error = '未确认保存，请重试。若记录已变化，请返回后重新打开。';
          });
        }
        return;
      }
    }
    if (!active) return;
    setState(() {
      if (share) {
        draft = next;
      } else {
        source = next;
        book = ReviewBook(next, today);
      }
      reset();
      busy = false;
    });
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(share ? '已另存受限草稿' : '已保存到本机')));
  }

  Widget choices(
    List<String> values,
    String? current,
    ValueChanged<String> choose,
  ) => Wrap(
    spacing: 8,
    children: [
      for (final v in values)
        ChoiceChip(
          label: Text(v),
          selected: v == current,
          onSelected: (_) => setState(() => choose(v)),
        ),
    ],
  );
  String label(ReviewEvent e) => e.item.join(' · ');
  String preview(String json) {
    final data = jsonDecode(json);
    return "${data['商品']} · ${data['型号']} · ${data['规格']}\n${(data['记录'] as List).map((r) => "${r['阶段']} · ${r['利益']} · ${r['感受']}${r['评分'] == null ? '' : ' · ${r['评分']} 分'}").join('\n')}";
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('好物追评')),
    body: SafeArea(
      child: ValueListenableBuilder(
        valueListenable: IdentityRepository.sessionRevision,
        builder: (context, _, child) {
          if (!active) return const SizedBox.shrink();
          if (busy) return const Center(child: CircularProgressIndicator());
          if (book == null) {
            return Center(
              child: TextButton(onPressed: load, child: Text(error)),
            );
          }
          return SingleChildScrollView(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text('仅本人本机可见。请对照好物笔记和收货记录手填，换新请另记批次。不会修改订单或当前件。'),
                if (pending != null) ...[
                  const Text('另建受限草稿', style: TextStyle(fontSize: 20)),
                  const Text(
                    '仅保留一份，确认将替换旧稿。请核对下方商品文字不含订单号、家庭、儿童或路径信息。原文、日期和批次不带入。',
                  ),
                  Text(preview(pending!)),
                ] else if (confirm) ...[
                  Text(
                    '核对$type · ${selected == null ? fields.take(4).map((c) => c.text.trim()).join(' · ') : label(selected!)}',
                  ),
                  Text(
                    '${fields[4].text} · $benefit · $verdict${score == null ? '' : ' · $score 分'}\n${fields[5].text}',
                  ),
                ] else ...[
                  Text(
                    selected == null ? '记录首购' : '$type · ${label(selected!)}',
                    style: const TextStyle(fontSize: 20),
                  ),
                  for (int i = selected == null ? 0 : 4; i < 6; i++)
                    TextField(
                      controller: fields[i],
                      maxLength: i == 5
                          ? 300
                          : i == 4
                          ? 10
                          : 40,
                      decoration: InputDecoration(
                        labelText: const [
                          '品名',
                          '型号',
                          '规格',
                          '批次',
                          '日期（年-月-日）',
                          '本人使用原文（不进草稿）',
                        ][i],
                      ),
                    ),
                  const Text('当时的利益关系'),
                  choices(benefits, benefit, (v) => benefit = v),
                  const Text('使用感受'),
                  choices(verdicts, verdict, (v) => verdict = v),
                  if (type == '单次使用')
                    choices(
                      ['1 分', '2 分', '3 分', '4 分', '5 分'],
                      score == null ? null : '$score 分',
                      (v) => score = int.parse(v[0]),
                    ),
                ],
                if (error.isNotEmpty)
                  Text(
                    error,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                FilledButton(
                  onPressed: save,
                  child: Text(
                    !confirm
                        ? '核对记录'
                        : pending == null
                        ? '确认保存'
                        : '确认另存',
                  ),
                ),
                if (confirm || selected != null)
                  TextButton(
                    onPressed: () => setState(() => reset()),
                    child: const Text('取消'),
                  ),
                if (!confirm && selected == null) ...[
                  const Divider(),
                  const Text('受限草稿 · 社区未开放，不能送审或发布'),
                  Text(draft == '[]' ? '暂无草稿' : preview(draft)),
                  for (final first in book!.events.where(
                    (e) => e.type == '首购',
                  )) ...[
                    const Divider(),
                    Text(
                      label(first),
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    for (final e in book!.events.where(first.matches))
                      Text(
                        '${e.type} · ${e.date} · ${e.benefit} · ${e.verdict}${e.score == null ? '' : ' · ${e.score} 分'}\n${e.note}',
                      ),
                    Wrap(
                      children: [
                        for (final kind in ['半年追评', '单次使用'])
                          TextButton(
                            onPressed: () => setState(() => reset(first, kind)),
                            child: Text(kind),
                          ),
                        TextButton(
                          onPressed: () => setState(() {
                            pending = book!.draft(first);
                            confirm = true;
                            error = '';
                          }),
                          child: const Text('另建草稿'),
                        ),
                      ],
                    ),
                  ],
                ],
              ],
            ),
          );
        },
      ),
    ),
  );
}

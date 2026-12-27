import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

import '../api/client.g.dart' show LocalFamily, HealthSelection;
import 'identity/data/identity_repository.dart';
import 'chat_service.dart';
import 'diary_store.dart';

typedef _Source = ({
  String stamp,
  String day,
  String name,
  String title,
  String body,
});

enum _Step { search, read, preview, send }

class MemorySearch extends StatefulWidget {
  const MemorySearch(this.repo, this.owner, this.client, {super.key});
  final IdentityRepository repo;
  final String owner;
  final http.Client Function() client;
  @override
  State<MemorySearch> createState() => _MemorySearchState();
}

class _MemorySearchState extends State<MemorySearch>
    with WidgetsBindingObserver {
  final query = TextEditingController();
  final session = IdentityRepository.sessionRevision.value,
      scope = IdentityRepository.receiptScope.value;
  List<LocalFamily> homes = [];
  String? family, model;
  MemoryActivity? choice;
  List<String> terms = [];
  bool adult = false;
  String status = '';
  List<_Source> results = [];
  _Source? selected;
  ChatConnection? connection;
  bool locked = false, busy = false;
  int epoch = 0;
  Timer? expiry;
  bool get active =>
      mounted &&
      !locked &&
      session == IdentityRepository.sessionRevision.value &&
      scope == IdentityRepository.receiptScope.value;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(lock);
    IdentityRepository.receiptScope.addListener(lock);
    run();
  }

  void clear() {
    epoch++;
    expiry?.cancel();
    connection?.close();
    connection = null;
    results = [];
    selected = null;
    model = null;
    choice = null;
    terms = [];
    status = '';
    busy = false;
  }

  void lock() {
    if (!mounted || locked) return;
    setState(() {
      locked = true;
      clear();
      homes = [];
      query.clear();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) lock();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(lock);
    IdentityRepository.receiptScope.removeListener(lock);
    clear();
    query.dispose();
    super.dispose();
  }

  Future<void> authorize(int ticket) async {
    final repo = widget.repo, owner = widget.owner;
    final devices = await repo.authenticatedOwner(
      owner,
      (a, t) => a.deviceBoard(t),
    );
    if (!devices.here.trusted) throw StateError("trust");
    final list = await repo.authenticatedOwner(
      owner,
      (a, t) => a.localFamilies(t),
    );
    if (!active || ticket != epoch) throw StateError('session');
    homes = list.items;
    final home = family;
    if (home != null && !homes.any((h) => h.familyId == home)) {
      family = null;
      throw StateError('scope');
    }
    final check = await repo.authenticatedOwner(
      owner,
      (a, t) => a.chatEligibility(t),
    );
    if (check.owner != owner) throw StateError('owner');
    if (!active || ticket != epoch) throw StateError('scope');
    adult = check.eligible && homes.isNotEmpty;
  }

  Future<List<_Source>> sources(int ticket) async {
    final repo = widget.repo, owner = widget.owner, home = family;
    if (query.text.trim().isEmpty) return [];
    final rows = <_Source>[];
    if (home != null) {
      final board = await repo.authenticatedOwner(
        owner,
        (a, t) => a.timelineBoard(t),
      );
      if (board.owner != owner) throw StateError('owner');
      for (final e in board.items) {
        if (e.family != home || e.kind != '成长' || e.member.isEmpty) continue;
        rows.add((
          stamp: jsonEncode(e.toJson()),
          day: e.date.split('T').first,
          name: e.label,
          title: e.kind,
          body: e.title,
        ));
      }
    } else {
      if (!adult) {
        final history = await repo.authenticatedOwner(
          owner,
          (a, t) =>
              a.healthTimeline(HealthSelection(owner: owner, target: ''), t),
        );
        for (final e in history.items) {
          if (e.category != '成长' || !e.author.startsWith('记录人 ')) continue;
          rows.add((
            stamp: jsonEncode(e.toJson()),
            day: (e.occurred.isEmpty ? e.recorded : e.occurred)
                .split('T')
                .first,
            name: e.author,
            title: e.category,
            body: e.value,
          ));
        }
      }
      for (final r in await diaryRows(owner)) {
        if (r['author'] != owner ||
            r.containsKey('trashedAt') ||
            r.containsKey('journalFamily') ||
            r.containsKey('memberKey') ||
            r['subject'] != '自己' ||
            !{'日记', '时光日记'}.contains(r['kind'])) {
          continue;
        }
        rows.add((
          stamp: jsonEncode(r),
          day: "${r['occurredAt'] ?? r['time'] ?? ''}".split('T').first,
          name: '本人日记',
          title: r['title'] ?? r['kind'],
          body: r['body'] as String,
        ));
      }
    }
    final term = query.text.trim().toLowerCase();
    return rows
        .where(
          (e) => '${e.day} ${e.title} ${e.body}'.toLowerCase().contains(term),
        )
        .toList();
  }

  Future<void> run([
    _Step step = _Step.search,
    _Source? item,
    MemoryActivity? activity,
  ]) async {
    if (!active || busy) return;
    final chat = connection, chosen = model;
    if (step == _Step.send) connection = null;
    setState(() {
      clear();
      busy = true;
    });
    final ticket = epoch;
    bool current() => active && ticket == epoch;
    try {
      await authorize(ticket);
      if (!current()) return;
      if ((step == _Step.send || step == _Step.preview) &&
          (!adult || family != null || activity == null)) {
        throw StateError('adult');
      }
      final rows = step == _Step.search || step == _Step.read
          ? await sources(ticket)
          : const <_Source>[];
      if (!current()) return;
      if (item != null && !rows.contains(item)) throw StateError('source');
      switch (step) {
        case _Step.search:
          results = rows;
          if (rows.isEmpty && query.text.trim().isNotEmpty) {
            status = '没有可靠记录，请换个日期或关键词。';
          }
        case _Step.read:
          selected = item;
        case _Step.preview:
          final c = connection = ChatConnection(
            widget.repo,
            widget.owner,
            widget.client,
          );
          c.foreground = current;
          final choice = await c.load();
          if (!current()) return;
          this.choice = activity;
          if (choice?.enabled == true) {
            model = choice!.model;
          } else {
            status = '请先在助手中选择模型并启用，本机查找仍可用。';
          }
        case _Step.send:
          connection = chat;
          chat!.foreground = current;
          final reply = await chat.suggestMemoryTerms(
            chosen!,
            activity!,
            () async {
              await authorize(ticket);
              if (!current() || !adult || family != null) {
                throw StateError('changed');
              }
            },
          );
          if (!current()) return;
          terms = activity.suggestions(reply);
          status = terms.isEmpty ? '没有可靠建议，请继续本机查找。' : '点选建议词，在本机查找原文';
      }
      if (results.isNotEmpty ||
          selected != null ||
          model != null ||
          terms.isNotEmpty) {
        expiry = Timer(const Duration(seconds: 10), () {
          if (current()) {
            setState(() {
              clear();
              status = '请重新查找以核对权限。';
            });
          }
        });
      }
    } catch (error) {
      if (current()) {
        clear();
        adult = false;
        homes = [];
        family = null;
        status = error is ChatIssue
            ? '无法核对或完成请求。${error.message}'
            : '无法核对来源或权限，请重新查找。';
      }
    } finally {
      if (mounted && active) {
        setState(() {
          if (epoch == ticket) busy = false;
        });
      }
      if (step == _Step.send) chat?.close();
    }
  }

  @override
  Widget build(BuildContext context) {
    final row = selected;
    return Scaffold(
      appBar: AppBar(title: const Text('AI 检索往事')),
      body: !active
          ? const Center(child: Text('请重新打开检索'))
          : SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('关键词只在本机匹配。联网核对权限，成长记录仅在本机查看。'),
                  Wrap(
                    spacing: 8,
                    children: [
                      ChoiceChip(
                        label: const Text('本人'),
                        selected: family == null,
                        onSelected: busy
                            ? null
                            : (_) => setState(() {
                                clear();
                                family = null;
                                query.clear();
                              }),
                      ),
                      for (final h in homes)
                        ChoiceChip(
                          label: Text(
                            '${h.name} · ${h.familyId.substring(0, 8)}',
                          ),
                          selected: family == h.familyId,
                          onSelected: busy
                              ? null
                              : (_) => setState(() {
                                  clear();
                                  family = h.familyId;
                                  query.clear();
                                }),
                        ),
                    ],
                  ),
                  TextField(
                    controller: query,
                    enabled: !busy,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: InputDecoration(
                      labelText: family == null
                          ? '本人日记或成长日期、关键词'
                          : '家庭成长日期、关键词',
                    ),
                    onChanged: (_) => setState(clear),
                    onSubmitted: (_) => run(),
                  ),
                  FilledButton(
                    onPressed: busy ? null : () => run(),
                    child: Text(busy ? '正在核对…' : '本机查找'),
                  ),
                  if (status.isNotEmpty) Text(status),
                  for (final e in results)
                    ListTile(
                      title: Text(e.title),
                      subtitle: Text(
                        '${e.day} · ${e.name}\n${e.body}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => run(_Step.read, e),
                    ),
                  if (row != null) ...[
                    Text('原文 · ${row.day} · ${row.name}'),
                    Text(row.title),
                    SelectableText(row.body),
                  ],
                  if (!busy &&
                      adult &&
                      family == null &&
                      row == null &&
                      results.isEmpty) ...[
                    if (terms.isNotEmpty)
                      Wrap(
                        children: [
                          for (final term in terms)
                            ActionChip(
                              label: Text(term),
                              onPressed: () {
                                query.text = term;
                                run();
                              },
                            ),
                        ],
                      )
                    else if (model == null) ...[
                      const Text('AI 找相关词 · 仅限成人本人活动'),
                      const Text('单独选择本人的活动来预览，不读取搜索词或命中内容。'),
                      Wrap(
                        spacing: 8,
                        children: [
                          for (final a in MemoryActivity.values)
                            ActionChip(
                              label: Text(a.topic),
                              onPressed: () => run(_Step.preview, null, a),
                            ),
                        ],
                      ),
                    ] else ...[
                      Text('仅本次发送至硅基流动 · $model，可能计费。不会发送日期、原文或搜索词。'),
                      Text(choice!.prompt),
                      Wrap(
                        children: [
                          TextButton(
                            onPressed: () => setState(clear),
                            child: const Text('取消'),
                          ),
                          FilledButton(
                            onPressed: () => run(_Step.send, null, choice),
                            child: const Text('确认仅发送本次活动'),
                          ),
                        ],
                      ),
                    ],
                  ],
                ],
              ),
            ),
    );
  }
}

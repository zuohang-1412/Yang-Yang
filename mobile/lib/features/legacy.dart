import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../api/client.g.dart';
import 'diary_store.dart';
import 'legacy_review.dart';
import 'museum.dart';
import 'family_gift.dart';
import 'identity/data/identity_repository.dart';
import 'oral_history.dart';
import 'reminders.dart' show vault;
import 'take_story.dart' show portableWork;

const _conditions = {'review': '身后人工核验通过', 'anniversary': '核验通过且已满一周年'};
const _policies = {'private': '保密', 'selected': '仅指定篇目', 'delete': '身后删除'};
typedef _Page = ({String label, String kind, String raw, String stamp});

String? legacyDiary(String owner, Map<String, dynamic> row) {
  const fields = {
    'author',
    'id',
    'kind',
    'subject',
    'time',
    'occurredAt',
    'title',
    'readingNote',
    'date',
    'backup',
    'recipients',
    'version',
    'body',
  };
  if (!row.keys.every(fields.contains) ||
      row['id'] is! String ||
      row['time'] is! String ||
      row['kind'] != '日记' ||
      row['body'] is! String ||
      (row['recipients'] != null && row['recipients'] is! List) ||
      !portableWork(row, owner)) {
    return null;
  }
  return sha256
      .convert(
        utf8.encode(
          jsonEncode([
            'legacy-diary-v1',
            owner,
            row['id'],
            row['version'],
            row['time'],
            row['occurredAt'],
            row['title'],
            row['body'],
          ]),
        ),
      )
      .toString();
}

final legacyRowsProvider =
    Provider<Future<List<Map<String, dynamic>>> Function(String)>(
      (_) => diaryRows,
    );

class LegacyPage extends ConsumerStatefulWidget {
  const LegacyPage(this.repo, this.owner, {super.key});
  final IdentityRepository repo;
  final String owner;
  @override
  ConsumerState<LegacyPage> createState() => _LegacyState();
}

class _LegacyState extends ConsumerState<LegacyPage>
    with WidgetsBindingObserver {
  final session = IdentityRepository.sessionRevision.value;
  int epoch = 0;
  Timer? timer;
  bool busy = false, preview = false, missing = false;
  String message = '', policy = '';
  List<GiftHome> homes = [];
  GiftHome? home;
  List<OralPeer> peers = [];
  OralPeer? peer;
  LegacyView? view, overview;
  List<OralClip> clips = [];
  Map<String, String> recordings = {};
  Map<String, _Page> sources = {};
  Map<String, LegacyEntry> picks = {};
  bool get live =>
      mounted && session == IdentityRepository.sessionRevision.value;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(stop);
    load();
  }

  void clear() {
    sources = {};
    picks = {};
    view = null;
    preview = false;
    clips = [];
    recordings = {};
    policy = '';
    missing = false;
  }

  void stop() {
    timer?.cancel();
    epoch++;
    if (mounted) {
      setState(() {
        clear();
        overview = null;
        homes = [];
        home = null;
        peers = [];
        peer = null;
        busy = false;
        message = '请重新核对';
      });
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    epoch++;
    IdentityRepository.sessionRevision.removeListener(stop);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      stop();
    } else if (live) {
      load();
    }
  }

  Future<T> call<T>(Future<T> Function(ApiClient, String) fn) => widget.repo
      .authenticatedOwner(widget.owner, fn)
      .timeout(const Duration(seconds: 3));

  Future<Map<String, _Page>> readSources(
    GiftBoard board,
    String family,
    String recipient,
    bool diary,
  ) async {
    final pages = <String, _Page>{};
    final owner = widget.owner;
    for (final i in board.items.where(
      (i) =>
          i.mine &&
          i.ready &&
          i.bound &&
          i.family == family &&
          i.recipient == recipient,
    )) {
      final raw = await vault.read(
        key: 'gift.v1.$owner.$family.$recipient.${i.digest}',
      );
      if (raw == null) continue;
      final bytes = ['影像', '视频', '语音'].contains(i.kind)
          ? base64Decode(raw)
          : utf8.encode(raw);
      if (sha256.convert(bytes).toString() != i.digest) continue;
      final authors = i.signers.map((s) => s.name).join('、');
      pages[i.digest] = (
        label:
            '${i.kind} · ${i.occurred} · 作者 ${i.author}\n核准人 $authors ${i.measured}',
        kind: i.kind,
        raw: raw,
        stamp: i.stamp,
      );
    }
    if (diary) {
      if (await widget.repo.diaryOwner() != owner || !live) {
        throw StateError('owner');
      }
      for (final row in await ref.read(legacyRowsProvider)(owner)) {
        final key = legacyDiary(owner, row);
        if (key != null) {
          pages[key] = (
            label: '私人日记 · ${row['occurredAt'] ?? row['time']} · $owner',
            kind: '日记',
            raw: [
              if (row['title'] != null) row['title'],
              row['body'],
            ].join('\n'),
            stamp: '',
          );
        }
      }
    }
    return pages;
  }

  Future<void> load({
    String action = 'list',
    bool watch = false,
    bool inspect = false,
    String notice = '',
  }) async {
    if (!live || busy) return;
    timer?.cancel();
    final id = ++epoch;
    bool active() => live && epoch == id;
    final selected = peer;
    final family = home?.familyId;
    final old = view;
    final draft = Map.of(picks);
    if (!watch) {
      setState(() {
        busy = true;
        message = '';
      });
    }
    try {
      if (family == null) {
        const empty = '00000000-0000-0000-0000-000000000000';
        final status = await call(
          (api, t) => api.legacyIntent(
            LegacyRequest(
              family: empty,
              recipient: empty,
              expected: '',
              action: action == 'list' ? 'overview' : action,
              policy: action == 'policy' ? policy : '',
              revision: overview?.revision ?? 0,
            ),
            t,
          ),
        );
        if (!active()) return;
        overview = status;
        policy = '';
      }
      final board = await call((api, t) => api.giftBoard(t));
      if (!active()) return;
      final nextHomes = board.homes.where((h) => h.people.isNotEmpty).toList();
      final nextHome = family == null
          ? null
          : nextHomes.singleWhere((h) => h.familyId == family);
      OralBoard? oral;
      LegacyView? result;
      var pages = <String, _Page>{};
      if (family != null) {
        oral = await call(
          (api, t) =>
              api.oralHistory(OralRequest(family: family, action: 'list'), t),
        );
        if (!active()) return;
        if (selected != null) {
          if (!oral!.peers.any(
            (p) => p.name == selected.name && p.ref == selected.ref,
          )) {
            throw StateError('peer');
          }
          Future<LegacyView> request(String op) => call(
            (api, t) => api.legacyIntent(
              LegacyRequest(
                family: family,
                recipient: selected.ref,
                expected: selected.name,
                action: op,
                revision: old?.revision ?? 0,
                policy: op == 'policy' ? policy : '',
                entries: op == 'save' ? draft.values.toList() : [],
              ),
              t,
            ),
          );
          final latest = await request('list');
          if (!active()) return;
          if (old != null && old.revision != latest.revision) {
            throw StateError('revision');
          }
          if (action != 'withdraw' && action != 'policy') {
            pages = await readSources(
              board,
              family,
              selected.ref,
              latest.policy == 'selected',
            );
            if (!active()) return;
            if (old != null &&
                (latest.paused != old.paused ||
                    draft.values.any(
                      (e) => pages[e.digest]?.stamp != e.stamp,
                    ))) {
              throw StateError('source');
            }
          }
          if (action != 'list') {
            result = await request(action);
            if (!active()) return;
          } else {
            result = latest;
          }
        }
      }
      if (!active()) return;
      final assigned =
          oral?.items
              .where((c) => c.mine && c.planned == selected?.name)
              .toList() ??
          <OralClip>[];
      final audio = <String, String>{};
      if (inspect || preview) {
        if (assigned.length != clips.length ||
            assigned.any(
              (c) => !clips.any(
                (old) => old.ref == c.ref && old.revision == c.revision,
              ),
            )) {
          throw StateError('oral changed');
        }
        for (final c in assigned) {
          if (!inspect && recordings.containsKey(c.ref)) {
            audio[c.ref] = recordings[c.ref]!;
            continue;
          }
          final played = await call(
            (api, t) => api.oralHistory(
              OralRequest(family: family!, action: 'play', ref: c.ref),
              t,
            ),
          );
          if (!active()) return;
          final item = played.items.single;
          if (!item.mine ||
              item.ref != c.ref ||
              item.revision != c.revision ||
              item.planned != selected?.name ||
              item.audio.isEmpty) {
            throw StateError('oral changed');
          }
          audio[c.ref] = item.audio;
        }
      }
      if (!active()) return;
      setState(() {
        busy = false;
        homes = nextHomes;
        home = nextHome;
        peers = oral?.peers ?? [];
        clips = assigned;
        recordings = inspect || preview && action == 'list' ? audio : {};
        view = result;
        sources = pages;
        if (old == null || action != 'list') {
          picks = {
            for (final e in result?.entries ?? <LegacyEntry>[]) e.digest: e,
          };
          preview = false;
          policy = '';
          missing = picks.values.any((e) => pages[e.digest]?.stamp != e.stamp);
          if (missing) picks = {};
        } else if (inspect) {
          preview = true;
        }
        if (!watch) {
          message = switch (action) {
            'withdraw' => '已撤回本组安排',
            'clear' => '已撤回全部非口述史安排',
            'list' => notice,
            _ => '已确认 · 仅本人可见',
          };
        }
      });
      if ((action == 'policy' || action == 'withdraw') && family != null) {
        setState(clear);
        await load(notice: message);
        return;
      }
      if (selected != null) {
        timer = Timer(const Duration(seconds: 4), () => load(watch: true));
      }
    } catch (_) {
      if (active()) {
        stop();
        setState(() => message = '暂时无法核对，已隐藏内容。请联网刷新并重新选择。');
      }
    }
  }

  Widget button(String text, VoidCallback tap) =>
      TextButton(onPressed: busy ? null : tap, child: Text(text));
  Widget source(String key, _Page p) {
    final e = picks[key];
    final health = p.kind == '身高体重变化';
    final memoir = p.kind == '成长里程碑';
    void select(String? condition, {bool? group}) {
      setState(() {
        if (condition == null) {
          picks.remove(key);
          return;
        }
        picks[key] = LegacyEntry(
          source: p.kind == '日记' ? 'diary' : 'gift',
          digest: key,
          condition: condition,
          health: health,
          memoir: group ?? e?.memoir ?? memoir,
          stamp: p.stamp,
        );
      });
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(p.label),
            if (p.kind == '影像')
              Image.memory(base64Decode(p.raw), height: 140)
            else if (p.kind == '语音' || p.kind == '视频')
              ContributionPlayer(
                p.raw,
                video: p.kind == '视频',
                key: ValueKey(key),
              )
            else
              Text(p.raw),
            if (!preview) ...[
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: e != null,
                onChanged: (v) => select(v == true ? 'review' : null),
                title: Text(
                  health
                      ? '单独授权这份健康资料'
                      : memoir
                      ? '作为回忆录篇章'
                      : '选择${p.kind}',
                ),
              ),
              if (e != null && !health && !memoir && p.kind != '日记')
                CheckboxListTile(
                  value: e.memoir,
                  title: const Text('编入回忆录'),
                  onChanged: (v) => select(e.condition, group: v),
                ),
              if (e != null)
                for (final c in _conditions.entries)
                  ChoiceChip(
                    label: Text(c.value),
                    selected: e.condition == c.key,
                    onSelected: (_) => select(c.key),
                  ),
            ] else if (e != null)
              Text(
                '${e.memoir ? "回忆录 · " : ""}${e.health ? "健康资料另行核验 · " : ""}${_conditions[e.condition]}',
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final v = view;
    final global = overview;
    return Scaffold(
      appBar: AppBar(title: const Text('时光传承')),
      body: AbsorbPointer(
        absorbing: busy,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '仅本人预览，身后交付未开放。失联不触发交付，不转移账号，不授权记忆馆展示。助手记忆、密码、会话、密钥与验证凭据均排除。',
              ),
              if (message.isNotEmpty) Text(message),
              if (live)
                button('重新核对', () {
                  stop();
                  load();
                }),
              if (home == null && global != null) ...[
                Text('所有家庭的日记 · ${_policies[global.policy]}'),
                for (final p in _policies.entries)
                  if (p.key != global.policy)
                    button(p.value, () => setState(() => policy = p.key)),
                button('撤回全部非口述史安排', () => setState(() => policy = 'clear')),
                if (policy.isNotEmpty) ...[
                  const Text(
                    '所有家庭一并更新，包括已离开的接收人。保密或身后删除会撤销指定篇目，不提前删除原稿。口述史请逐段撤回。',
                  ),
                  if (policy == 'clear')
                    button('确认全部撤回', () => load(action: 'clear'))
                  else
                    button(
                      '确认日记意愿 · ${_policies[policy]}',
                      () => load(action: 'policy'),
                    ),
                ],
              ],
              for (final h in homes)
                button('家庭 · ${h.name}', () {
                  setState(() {
                    clear();
                    home = h;
                    peers = [];
                    peer = null;
                  });
                  load();
                }),
              if (home != null) ...[
                OralButton(home!.familyId),
                if (memorialDrill) MuseumButton(home!.familyId),
                const Text('人工核验尚未开放。无安排不自动交付，其他申请单独受理。'),
                if (const bool.fromEnvironment('YY_REVIEW_DRILL'))
                  for (final p in peers)
                    button('核验演练 · ${p.name}', () {
                      final family = home!.familyId;
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => LegacyReviewPage(
                            widget.repo,
                            widget.owner,
                            family,
                            p,
                          ),
                        ),
                      );
                    }),
                const Text('在家庭口述史逐段指定或撤回。其他素材请先在家人选礼登记本人原作并取得全员转交许可。'),
                if (peers.isEmpty && !busy) const Text('暂无可指定的成年家人'),
                for (final p in peers)
                  button('查看 · ${p.name}', () {
                    setState(() {
                      clear();
                      peer = p;
                    });
                    load();
                  }),
              ],
              if (v != null) ...[
                Text('${preview ? "副本预览" : "接收人"} · ${peer!.name}'),
                for (final c in clips) ...[
                  Text(
                    '已安排口述史 · 讲述人 ${c.speaker} · 整理人 ${c.editor} · ${c.recorded}\n${c.transcript}\n原声与文字 · ${_conditions[c.condition]}',
                  ),
                  if (preview && recordings[c.ref] != null)
                    ContributionPlayer(
                      recordings[c.ref]!,
                      key: ValueKey('oral-${c.ref}'),
                    ),
                ],
                if (!preview) ...[
                  Text('本人全部家庭的日记 · ${_policies[v.policy]}'),
                  for (final p in _policies.entries)
                    if (p.key != v.policy)
                      button(p.value, () => setState(() => policy = p.key)),
                  if (policy.isNotEmpty) ...[
                    const Text('保密或身后删除会撤销所有家庭的指定篇目，不会提前删除原稿。'),
                    button(
                      '确认日记意愿 · ${_policies[policy]}',
                      () => load(action: 'policy'),
                    ),
                  ],
                  if (v.paused || missing)
                    const Text('授权变化或本机缺件，已暂停。可撤回后重新安排。'),
                  if (v.paused || v.entries.isNotEmpty)
                    button('撤回本组安排', () => load(action: 'withdraw')),
                  if (v.entries.isNotEmpty && !missing)
                    Text('已确认 ${v.entries.length} 项 · 修改后请重新预览'),
                ],
                if (!v.paused && !missing) ...[
                  if (sources.isEmpty) const Text('本机暂无可安排的原稿'),
                  for (final s in sources.entries)
                    if (!preview || picks.containsKey(s.key))
                      source(s.key, s.value),
                ],
                if (preview) ...[
                  if (picks.isNotEmpty)
                    const Text(
                      '确认将替换此人的非口述史安排。请逐项核对作者、日期和条件，确认不含他人隐私、凭据或未经单独许可的健康信息。',
                    )
                  else
                    const Text('口述史已逐段确认，无需重复保存。此预览不会改变其他安排。'),
                  button(
                    '返回修改',
                    () => setState(() {
                      preview = false;
                      recordings = {};
                    }),
                  ),
                  if (picks.isNotEmpty)
                    button('确认本组安排', () => load(action: 'save')),
                ] else if (picks.isNotEmpty || clips.isNotEmpty)
                  button('按人预览', () => load(inspect: true)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

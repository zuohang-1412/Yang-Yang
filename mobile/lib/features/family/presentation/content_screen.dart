import 'package:crypto/crypto.dart';

import '../../../api/transport.dart';

import 'package:yangyang/app/design.dart';

import '../../delete_dialog.dart';

import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:uuid/uuid.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../../identity/data/identity_repository.dart';

typedef Access = ({
  String family,
  String owner,
  String recipient,
  String asset,
  String key,
  int revision,
});

Access access(ContentRow row, String key) => (
  family: row.familyId,
  owner: row.creator,
  recipient: row.recipient,
  asset: row.asset,
  key: key,
  revision: row.grants.firstWhere((g) => g.key == key).revision,
);

class ContentCache {
  final index = <Access>{};
  final pending = <Access>{};
  final previews = <Access, String>{};
  void reconcile(List<ContentRow> rows) {
    index
      ..clear()
      ..addAll([
        for (final r in rows)
          if (!r.outgoing)
            for (final g in r.grants) access(r, g.key),
      ]);
    pending.retainAll(index);
    previews.removeWhere((a, _) => !index.contains(a));
  }
}

class ContentScreen extends ConsumerStatefulWidget {
  const ContentScreen({super.key});
  @override
  ConsumerState<ContentScreen> createState() => _ContentState();
}

class _ContentState extends ConsumerState<ContentScreen> {
  static const labels = {
    'view': '查看',
    'react': '互动',
    'record': '代记',
    'edit': '编辑',
    'download': '下载',
    'share': '分享',
    'export': '导出',
    'transfer': '转交',
  };
  final cache = ContentCache();
  Map<String, String> downloaded = {};
  String? slot;
  Future<void> downloads(
    List<ContentRow>? latest, {
    Access? used,
    String? value,
  }) async {
    if (!mounted || session != IdentityRepository.sessionRevision.value) return;
    slot ??= await ref
        .read(identityProvider)
        .authenticated(
          (_, token) async =>
              'yy.download.${sha256.convert(utf8.encode(token))}',
        );
    final key = slot!;
    if (!mounted || session != IdentityRepository.sessionRevision.value) return;
    final stored = Map<String, String>.from(
      jsonDecode(await drafts.read(key: key) ?? '{}'),
    );
    if (latest != null) {
      final allowed = <String>{};
      for (final row in latest) {
        if (row.outgoing ||
            !row.grants.any((g) => g.key == 'download') ||
            !row.grants.any((g) => g.key == 'view')) {
          continue;
        }
        final a = access(row, 'download');
        final id = jsonEncode([
          a.family,
          a.owner,
          a.recipient,
          a.asset,
          a.revision,
          access(row, 'view').revision,
        ]);
        allowed.add(id);
        if (used == a && value != null) stored[id] = value;
      }
      stored.removeWhere((k, _) => !allowed.contains(k));
      if (stored.isEmpty) {
        await drafts.delete(key: key);
      } else {
        await drafts.write(key: key, value: jsonEncode(stored));
      }
    }
    if (mounted && session == IdentityRepository.sessionRevision.value) {
      downloaded = stored;
    }
  }

  Future<void> disconnected(Object error) async {
    downloaded = {};
    try {
      await downloads(
        error is ApiFailure && error.code == 'network' ? null : [],
      );
    } catch (_) {
      downloaded = {};
    }
  }

  Timer? timer;
  bool checking = false;
  bool offline = false;
  @override
  void dispose() {
    IdentityRepository.sessionRevision.removeListener(lockRecords);
    timer?.cancel();
    super.dispose();
  }

  Future<void> refresh({bool send = false}) async {
    if (busy || checking) return;
    checking = true;
    final repo = ref.read(identityProvider);
    try {
      final data = await repo.authenticated((api, t) => api.contentList(t));
      if (!mounted || session != IdentityRepository.sessionRevision.value) {
        return;
      }
      await downloads(data.items);
      if (!mounted || session != IdentityRepository.sessionRevision.value) {
        return;
      }
      setState(() {
        offline = false;
        cache.reconcile(data.items);
        trash = data.trash;
        // Only preserve selections whose complete authorization snapshot is unchanged.
        final selected = {
          for (final old in chosen)
            if (old.outgoing) jsonEncode(old.toJson()): old,
        };
        rows = [
          for (final row in data.items)
            selected[jsonEncode(row.toJson())] ?? row,
        ];
        chosen.retainAll(rows);
        if (send) message = '没有仍有效的待发任务';
      });
      if (send) {
        for (final a in cache.pending.toList()) {
          if (!mounted || session != IdentityRepository.sessionRevision.value) {
            return;
          }
          final result = await repo.authenticated(
            (api, t) => api.sendPending(
              Pending(
                familyId: a.family,
                creator: a.owner,
                recipient: a.recipient,
                asset: a.asset,
                key: a.key,
                revision: a.revision,
              ),
              t,
            ),
          );
          if (!mounted || session != IdentityRepository.sessionRevision.value) {
            return;
          }
          setState(() {
            cache.pending.remove(a);
            cache.previews[a] = result.result;
            message = '';
          });
        }
      }
    } catch (error) {
      await disconnected(error);
      if (mounted) {
        setState(() {
          offline = true;
          rows.removeWhere((r) => !r.outgoing);
          cache.index.clear();
          cache.previews.clear();
          message = '请联网核权后重试';
        });
      }
    } finally {
      checking = false;
    }
  }

  List<TrashEntry> trash = [];
  List<ContentRow> rows = [];
  String message = '';
  bool busy = false;
  @override
  void initState() {
    super.initState();
    IdentityRepository.sessionRevision.addListener(lockRecords);
    load();
    timer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (rows.isNotEmpty ||
          trash.isNotEmpty ||
          offline ||
          cache.index.isNotEmpty ||
          cache.pending.isNotEmpty) {
        refresh();
      }
    });
  }

  Future<void> load([ContentAction? action, Access? used]) async {
    if (busy || checking) return;
    setState(() {
      busy = true;
      message = '';
    });
    final repo = ref.read(identityProvider);
    try {
      final result = action == null
          ? ''
          : (await repo.authenticated((api, t) => api.contentAction(action, t)))
                .result;
      final data = await repo.authenticated((api, t) => api.contentList(t));
      if (!mounted || session != IdentityRepository.sessionRevision.value) {
        return;
      }
      await downloads(data.items, used: used, value: result);
      if (!mounted || session != IdentityRepository.sessionRevision.value) {
        return;
      }
      final previous = chosen.toList();
      trash = data.trash;
      rows = data.items;
      offline = false;
      cache.reconcile(rows);
      if (used != null && cache.index.contains(used)) {
        cache.previews[used] = result;
      }
      chosen
        ..clear()
        ..addAll(
          rows.where(
            (r) => previous.any(
              (i) =>
                  i.familyId == r.familyId &&
                  i.creator == r.creator &&
                  i.recipient == r.recipient &&
                  i.asset == r.asset,
            ),
          ),
        );
      message = used == null ? result : '';
    } catch (error) {
      await disconnected(error);
      chosen.clear();
      rows = [];
      offline = true;
      cache.index.clear();
      cache.previews.clear();
      message = '无法核实权限，请刷新后重试。';
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  final chosen = <ContentRow>{};
  String permission = 'view';

  Future<void> submit(List<ContentRow> items, String mode, String key) async {
    if (busy || checking || items.isEmpty) return;
    setState(() {
      busy = true;
      message = '';
    });
    try {
      final body = Batch(
        items: [
          for (final r in items)
            Selection(
              familyId: r.familyId,
              creator: r.creator,
              recipient: r.recipient,
              asset: r.asset,
            ),
        ],
        key: key,
        mode: mode,
      );
      final response = await ref
          .read(identityProvider)
          .authenticated((api, t) => api.batchContent(body, t));
      if (!mounted) return;
      busy = false;
      await load();
      if (mounted && mode == 'use') {
        final a = access(items.single, key);
        if (cache.index.contains(a)) {
          if (a.key == 'download') {
            await downloads(rows, used: a, value: response.result);
          }
          if (mounted && cache.index.contains(a)) {
            setState(() => cache.previews[a] = response.result);
          }
        }
        return;
      }
      if (mounted && rows.isNotEmpty) {
        setState(
          () => message = response.result.split('\n').toSet().join(' · '),
        );
      }
    } catch (_) {
      if (!mounted) return;
      busy = false;
      await load();
      if (mounted) setState(() => message = '未能确认提交，请核对最新权限后改选。');
    }
  }

  Widget batch(List<ContentRow> family) {
    final selected = family.where(chosen.contains).toList();
    final guarded = ['share', 'export', 'transfer'].contains(permission);
    List<String> missing(ContentRow r) => [
      if (guarded && r.asset == 'group')
        for (final person in ['甲', '乙'])
          if (!r.approvals.split(',').contains(person + permission)) person,
    ];
    Widget pick(String label, Iterable<ContentRow> items) => TextButton(
      onPressed: busy
          ? null
          : () => setState(() {
              chosen
                ..clear()
                ..addAll(items);
            }),
      child: Text(label),
    );
    return ExpansionTile(
      title: Text(
        '批量核对 · ${family.first.home} · ${family.first.familyId.substring(0, 6)}',
      ),
      children: [
        Wrap(
          children: [
            pick('家庭全选', family),
            for (final r in family.where((r) => r.asset == 'spring'))
              pick(
                '成员 · ${r.name} ${r.recipient.substring(0, 6)}',
                family.where((i) => i.recipient == r.recipient),
              ),
            for (final album in family.map((r) => r.album).toSet())
              pick('$album相册', family.where((r) => r.album == album)),
            pick('单条 · 阅读', family.where((r) => r.asset == 'home')),
            pick('单条 · 春游', family.where((r) => r.asset == 'spring')),
            pick('单条 · 合影', family.where((r) => r.asset == 'group')),
            pick('清空', []),
          ],
        ),
        Wrap(
          children: [
            for (final e in labels.entries)
              ChoiceChip(
                label: Text(e.value),
                selected: permission == e.key,
                onSelected: busy
                    ? null
                    : (_) => setState(() => permission = e.key),
              ),
          ],
        ),
        for (final r in family) ...[
          if (r.asset != 'spring')
            TextButton(
              onPressed: busy ? null : () => remove(r),
              child: Text('删除共同记录 · ${r.asset == "home" ? "居家阅读" : "甲乙合影"}'),
            ),
          CheckboxListTile(
            value: chosen.contains(r),
            onChanged: busy
                ? null
                : (v) => setState(() {
                    chosen.removeWhere((i) => i.familyId != r.familyId);
                    if (v == true) {
                      chosen.add(r);
                    } else {
                      chosen.remove(r);
                    }
                  }),
            title: Text(
              '${r.name} · ${r.recipient.substring(0, 6)} · ${r.asset == "spring"
                  ? "春游"
                  : r.asset == "home"
                  ? "居家阅读"
                  : "甲乙合影"}',
            ),
            subtitle: Text(
              '当前：${r.permissions.isEmpty ? "无" : r.permissions.split(",").map((k) => labels[k]).join("、")}${missing(r).isEmpty ? "" : " · 缺${missing(r).join("、")}的${labels[permission]}授权，可取消此项"}',
            ),
          ),
        ],
        Wrap(
          children: [
            FilledButton(
              onPressed:
                  busy ||
                      selected.isEmpty ||
                      selected.any((r) => missing(r).isNotEmpty)
                  ? null
                  : () => submit(selected, 'allow', permission),
              child: Text('允许${labels[permission]}（${selected.length}项）'),
            ),
            TextButton(
              onPressed: busy || selected.isEmpty
                  ? null
                  : () => submit(selected, 'deny', permission),
              child: Text('撤销${labels[permission]}（${selected.length}项）'),
            ),
          ],
        ),
      ],
    );
  }

  final session = IdentityRepository.sessionRevision.value;
  void lockRecords() {
    timer?.cancel();
    setState(() {
      rows.clear();
      trash = [];
      downloaded.clear();
      cache.reconcile([]);
      message = '账号变化，请重新打开';
    });
  }

  Future<bool> updateRecord(
    ContentRow row,
    String text,
    String? inputOperation,
  ) async {
    if (busy ||
        checking ||
        session != IdentityRepository.sessionRevision.value ||
        text.trim().isEmpty) {
      return false;
    }
    setState(() => busy = true);
    bool staged = false;
    bool saved = false;
    try {
      final key = draftKey(row);
      final operation = await stageDraft(row, text);
      staged = true;
      if (inputOperation != null) {
        await acknowledgeDraft(inputKey(row), inputOperation);
      }
      if (!mounted || session != IdentityRepository.sessionRevision.value) {
        return false;
      }
      var conflict = false;
      final change = RecordEdit(
        operation: operation,
        familyId: row.familyId,
        creator: row.creator,
        recipient: row.recipient,
        asset: row.asset,
        text: text,
        version: row.recordVersion,
        editRevision: access(row, 'edit').revision,
        viewRevision: access(row, 'view').revision,
      );
      final result = await ref.read(identityProvider).authenticated((
        api,
        t,
      ) async {
        final fresh = await api.contentList(t);
        if (!mounted ||
            session != IdentityRepository.sessionRevision.value ||
            !fresh.items.any((next) => sameEditGrant(row, next))) {
          throw StateError('grant changed');
        }
        conflict = !fresh.items.any((next) => matchesDraft(row, next));
        // Retry the original operation even after a lost successful response.
        try {
          return await api.editRecord(change, t);
        } on ApiFailure catch (error) {
          if (conflict && error.code == 'content_unavailable') {
            throw const ApiFailure('edit_conflict');
          }
          rethrow;
        }
      });
      saved = true;
      await acknowledgeDraft(key, operation);
      if (mounted) setState(() => message = result.result);
    } catch (error) {
      if (mounted && session == IdentityRepository.sessionRevision.value) {
        setState(
          () => message = error is ApiFailure && error.code == 'edit_conflict'
              ? '另一端已先保存，你的修改仅留在本机私密草稿中'
              : staged
              ? '未确认保存，本机已留私密草稿，请核对最新内容'
              : '草稿写入失败，未提交，请重试',
        );
      }
      if (!staged) return false;
    } finally {
      if (mounted) setState(() => busy = false);
    }
    if (mounted) await refresh();
    return saved;
  }

  Future<void> restore(TrashEntry entry, String? reason) async {
    if (busy || session != IdentityRepository.sessionRevision.value) return;
    if (checking) {
      setState(() => message = '正在核对权限，请稍后重试');
      return;
    }
    setState(() => busy = true);
    try {
      final result = await ref
          .read(identityProvider)
          .authenticated(
            (api, t) => reason != null
                ? api.eraseRecord(
                    EraseRecord(
                      familyId: entry.familyId,
                      creator: entry.creator,
                      asset: entry.asset,
                      version: entry.version,
                      reason: reason,
                    ),
                    t,
                  )
                : api.restoreRecord(
                    RestoreRecord(
                      familyId: entry.familyId,
                      creator: entry.creator,
                      asset: entry.asset,
                      version: entry.version,
                    ),
                    t,
                  ),
          );
      if (mounted) {
        setState(() {
          trash = trash.where((item) => item != entry).toList();
          message = result.result;
        });
      }
    } catch (_) {
      if (mounted) setState(() => message = '操作未完成，请核对期限、权限和网络');
    } finally {
      if (mounted) setState(() => busy = false);
    }
    if (mounted && session == IdentityRepository.sessionRevision.value) {
      await refresh();
    }
  }

  Future<void> remove(ContentRow row) async {
    var days = 30;
    final local = !row.outgoing;
    final ok = await confirmRemoval(
      context,
      local
          ? '你将失去这条记录的全部授权。原件、其他家人的访问和已保存副本不变。'
          : '${row.home} · ${row.recordText}\n原件将移入回收站，默认保留 30 天。${row.affected} 位获授权家人将无法再访问，已保存副本不受影响。',
      localOnly: local,
      onDays: local ? null : (v) => days = v,
    );
    if (ok != true ||
        !mounted ||
        busy ||
        session != IdentityRepository.sessionRevision.value) {
      return;
    }
    setState(() => busy = true);
    try {
      final change = RecordDelete(
        trashDays: days,
        familyId: row.familyId,
        creator: row.creator,
        recipient: row.recipient,
        asset: row.asset,
        version: row.recordVersion,
        scope: row.scope,
        localOnly: local,
        viewRevision: local ? access(row, 'view').revision : 0,
      );
      final result = await ref
          .read(identityProvider)
          .authenticated((api, t) => api.deleteRecord(change, t));
      if (mounted && session == IdentityRepository.sessionRevision.value) {
        setState(() => message = result.result);
      }
    } catch (_) {
      if (mounted) setState(() => message = '记录或共享范围可能已变化，请刷新后重新核对并确认');
    } finally {
      if (mounted) setState(() => busy = false);
    }
    if (mounted && session == IdentityRepository.sessionRevision.value) {
      await refresh();
    }
  }

  Widget controls(ContentRow row) {
    final granted = row.permissions.split(',');
    final id = (row.outgoing ? row.recipient : row.creator).substring(0, 6);
    final label = switch (row.asset) {
      'home' => '居家阅读',
      'group' => '甲乙合影',
      _ => '春游',
    };
    return Padding(
      key: ValueKey((
        row.familyId,
        row.creator,
        row.recipient,
        row.asset,
        row.outgoing,
      )),
      padding: const EdgeInsets.only(bottom: 10),
      child: Surface(
        padding: 0,
        child: ExpansionTile(
          maintainState: true,
          title: Text(
            '$label · ${row.outgoing ? "授权给" : "来自"}${row.name}',
            style: Leaf.title.copyWith(fontSize: 16),
          ),
          subtitle: Text(
            '${row.home} · ${row.familyId.substring(0, 6)}　成员 $id',
            style: Leaf.caption,
          ),
          childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Divider(height: 16),
            if (!row.outgoing)
              for (final g in row.grants)
                if (cache.previews[access(row, g.key)] case final value?)
                  Text(value),
            if (row.recordText.isNotEmpty)
              TextButton(
                onPressed: busy ? null : () => remove(row),
                child: Text(row.outgoing ? '删除共同记录' : '从我这里移除'),
              ),
            if (row.recordText.isNotEmpty) Text('共同记录 · ${row.recordText}'),
            if (!row.outgoing &&
                granted.contains('view') &&
                granted.contains('edit'))
              _Editor(
                key: ValueKey(draftKey(row)),
                row: row,
                save: busy ? null : updateRecord,
                invalidate: () {
                  setState(() {
                    rows.removeWhere((r) => !r.outgoing);
                    cache.previews.clear();
                    message = '记录或权限已变化，请刷新核对';
                  });
                },
              ),
            Text(
              row.permissions.isEmpty
                  ? '尚未授权'
                  : '已授权 · ${granted.map((k) => labels[k] ?? k).join('、')}',
              style: Leaf.caption,
            ),
            Wrap(
              children: [
                if (!row.outgoing)
                  for (final k in ['share', 'transfer'])
                    if (granted.contains(k))
                      TextButton(
                        onPressed: busy
                            ? null
                            : () => setState(() {
                                final a = access(row, k);
                                if (!cache.pending.add(a)) {
                                  cache.pending.remove(a);
                                }
                              }),
                        child: Text(
                          '${cache.pending.contains(access(row, k)) ? "取消暂存" : "暂存"}${labels[k]}',
                        ),
                      ),
                for (final e in labels.entries)
                  if (row.outgoing || granted.contains(e.key))
                    TextButton(
                      onPressed: busy
                          ? null
                          : row.asset != "spring"
                          ? () => submit([row], "use", e.key)
                          : () => load(
                              ContentAction(
                                familyId: row.familyId,
                                creator: row.creator,
                                recipient: row.recipient,
                                key: e.key,
                                mode: !row.outgoing
                                    ? 'use'
                                    : granted.contains(e.key)
                                    ? 'deny'
                                    : 'allow',
                              ),
                              row.outgoing ? null : access(row, e.key),
                            ),
                      child: Text(
                        '${row.outgoing ? (granted.contains(e.key) ? "撤销" : "允许") : "使用"}${e.value}',
                      ),
                    ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) =>
      session != IdentityRepository.sessionRevision.value
      ? Scaffold(appBar: AppBar(title: const Text('账号变化，请重新打开')))
      : Scaffold(
          appBar: AppBar(
            title: const Text('共享与权限'),
            actions: [
              IconButton(
                onPressed: busy ? null : () => load(),
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
          body: SafeArea(
            child: Column(
              children: [
                if (offline && downloaded.isNotEmpty) ...[
                  const Text('离线 · 仅显示本机获准查看并下载的资料，授权可能已变。'),
                  SizedBox(
                    height: 100,
                    child: ListView(
                      children: [
                        for (final content in downloaded.values) Text(content),
                      ],
                    ),
                  ),
                ],
                if (cache.pending.isNotEmpty)
                  TextButton(
                    onPressed: busy ? null : () => refresh(send: true),
                    child: Text('核权并发送（${cache.pending.length}）'),
                  ),
                if (busy) const LinearProgressIndicator(),
                if (message.isNotEmpty) Text(message),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      const Note(
                        Icons.lock_outline_rounded,
                        '按记录分别授权。查看只提供预览，下载可保存原件。撤销后无法收回已保存的副本。',
                        tint: Leaf.sky,
                        tone: Leaf.lake,
                      ),
                      if (!busy && rows.isEmpty && message.isEmpty)
                        const Text('暂无可授权的成年家人'),
                      if (rows.any((r) => !r.outgoing)) const Section('家人分享给我'),
                      for (final row in rows.where((r) => !r.outgoing))
                        controls(row),
                      if (rows.any((r) => r.outgoing && r.asset == 'spring'))
                        const Section('我分享给家人'),
                      for (final row in rows.where(
                        (r) => r.outgoing && r.asset == 'spring',
                      ))
                        controls(row),
                      if (rows.any((r) => r.outgoing)) const Section('批量管理'),
                      if (trash.isNotEmpty)
                        ExpansionTile(
                          title: const Text('家庭记录回收站'),
                          children: [
                            for (final entry in trash)
                              TrashTile(
                                key: ValueKey(
                                  '${entry.creator}:${entry.asset}:${entry.version}',
                                ),
                                end: DateTime.parse(entry.expires),
                                title: '${entry.home} · ${entry.text}',
                                subtitle: trashTiming(
                                  entry.moved,
                                  entry.expires,
                                ),
                                restore: '恢复原件',
                                expired: refresh,
                                onAction: busy
                                    ? null
                                    : (reason) => restore(entry, reason),
                              ),
                          ],
                        ),
                      for (final id
                          in rows
                              .where((r) => r.outgoing)
                              .map((r) => r.familyId)
                              .toSet())
                        batch(
                          rows
                              .where((r) => r.outgoing && r.familyId == id)
                              .toList(),
                        ),
                      const Padding(
                        padding: EdgeInsets.all(12),
                        child: Text(
                          '这里使用示例记录。分享摘要和转交副本仅在模拟收件箱中展示，暂存内容仅在本页有效。',
                          style: Leaf.caption,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
}

// Several routes may share the same secure store. Serialize only local I/O.
Future<void>? _draftTail;
Future<T> _withDraftLock<T>(Future<T> Function() action) async {
  final previous = _draftTail;
  final done = Completer<void>();
  _draftTail = done.future;
  try {
    if (previous != null) await previous;
    return await action();
  } finally {
    if (identical(_draftTail, done.future)) _draftTail = null;
    done.complete();
  }
}

String inputKey(ContentRow row) => '${draftKey(row)}.input';

Future<String> stageDraft(ContentRow row, String text) =>
    _withDraftLock(() async {
      final key = draftKey(row);
      final old = await drafts.read(key: key);
      final previous = old == null ? null : jsonDecode(old);
      final operation =
          previous?['text'] == text && previous?['version'] == row.recordVersion
          ? previous['operation'] as String
          : const Uuid().v4();
      await drafts.write(
        key: key,
        value: jsonEncode({
          'operation': operation,
          'text': text,
          'version': row.recordVersion,
        }),
      );
      return operation;
    });

Future<void> acknowledgeDraft(String key, String operation) =>
    _withDraftLock(() async {
      final raw = await drafts.read(key: key);
      if (raw != null && jsonDecode(raw)['operation'] == operation) {
        await drafts.delete(key: key);
      }
    });

const drafts = FlutterSecureStorage(
  iOptions: IOSOptions(
    accessibility: KeychainAccessibility.unlocked_this_device,
  ),
);
String draftKey(ContentRow r) =>
    'yy.edit.${r.familyId}.${r.recipient}.${r.creator}.${r.asset}.${access(r, 'view').revision}.${access(r, 'edit').revision}';

bool sameEditGrant(ContentRow row, ContentRow next) =>
    !next.outgoing &&
    next.grants.any((g) => g.key == 'view') &&
    next.grants.any((g) => g.key == 'edit') &&
    draftKey(row) == draftKey(next);
bool matchesDraft(ContentRow row, ContentRow next) =>
    sameEditGrant(row, next) && next.recordVersion == row.recordVersion;

class _Editor extends ConsumerStatefulWidget {
  const _Editor({
    super.key,
    required this.row,
    required this.save,
    required this.invalidate,
  });
  final ContentRow row;
  final VoidCallback invalidate;
  final Future<bool> Function(ContentRow, String, String?)? save;
  @override
  ConsumerState<_Editor> createState() => _EditorState();
}

class _EditorState extends ConsumerState<_Editor> {
  final body = TextEditingController();
  bool open = false;
  late ContentRow base;
  String? inputOperation;

  Future<void> restore({bool input = false}) async {
    try {
      final session = IdentityRepository.sessionRevision.value;
      final original = widget.row;
      final raw = await _withDraftLock(
        () => drafts.read(key: input ? inputKey(original) : draftKey(original)),
      );
      if (!mounted || session != IdentityRepository.sessionRevision.value) {
        return;
      }
      final fresh = await ref
          .read(identityProvider)
          .authenticated((api, t) => api.contentList(t));
      if (!mounted ||
          !open ||
          session != IdentityRepository.sessionRevision.value) {
        return;
      }
      if (!fresh.items.any((r) => matchesDraft(original, r))) {
        setState(() {
          open = false;
          body.clear();
        });
        widget.invalidate();
        return;
      }
      if (raw != null) {
        final draft = jsonDecode(raw);
        setState(() {
          base = widget.row;
          if (input) inputOperation = draft['operation'] as String;
          body.text = draft['text'] as String;
        });
        if (draft['version'] != widget.row.recordVersion) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('草稿基于旧版，请对照上方最新正文后再保存')));
        }
        return;
      }
    } catch (_) {}
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('请联网刷新核权，或检查本机是否有草稿')));
    }
  }

  @override
  void dispose() {
    body.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!open) {
      return TextButton(
        onPressed: () => setState(() {
          base = widget.row;
          body.text = base.recordText;
          open = true;
        }),
        child: const Text('修改共同记录'),
      );
    }
    return Column(
      children: [
        const Text('输入会在本机单独暂存，取消会丢弃本次试写。保存会替换原私密草稿。'),
        TextField(
          controller: body,
          // A remote deletion can unmount this editor before Save.
          onChanged: (value) async {
            try {
              final key = inputKey(base);
              final operation = inputOperation = const Uuid().v4();
              final version = base.recordVersion;
              await _withDraftLock(
                () => drafts.write(
                  key: key,
                  value: jsonEncode({
                    'operation': operation,
                    'text': value,
                    'version': version,
                  }),
                ),
              );
            } catch (_) {
              if (context.mounted) {
                ScaffoldMessenger.of(
                  context,
                ).showSnackBar(const SnackBar(content: Text('本机草稿未能保存，请重试')));
              }
            }
          },
          maxLength: 500,
          enabled: widget.save != null,
          enableSuggestions: false,
          autocorrect: false,
          decoration: const InputDecoration(labelText: '共同记录正文'),
        ),
        TextButton(
          onPressed: widget.save == null
              ? null
              : () async {
                  final saved = await widget.save!(
                    base,
                    body.text,
                    inputOperation,
                  );
                  if (saved && mounted) setState(() => open = false);
                },
          child: const Text('保存共同记录'),
        ),
        if (base.recordVersion != widget.row.recordVersion)
          const Text('正文已更新，旧版不能覆盖。保存后可恢复私密草稿并核对。'),
        TextButton(
          onPressed: widget.save == null ? null : restore,
          child: const Text('恢复本机私密草稿'),
        ),
        TextButton(
          onPressed: widget.save == null ? null : () => restore(input: true),
          child: const Text('恢复本机暂存输入'),
        ),
        TextButton(
          onPressed: widget.save == null
              ? null
              : () async {
                  final operation = inputOperation;
                  if (operation != null) {
                    try {
                      await acknowledgeDraft(inputKey(base), operation);
                    } catch (_) {
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('暂存输入未清除，请重试')),
                        );
                      }
                      return;
                    }
                  }
                  if (mounted) {
                    setState(() {
                      inputOperation = null;
                      open = false;
                    });
                  }
                },
          child: const Text('取消修改'),
        ),
      ],
    );
  }
}

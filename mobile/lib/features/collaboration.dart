import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../api/client.g.dart';
import 'diary_store.dart' show clipChannel;
import 'growth_movie.dart' show saveMovie;
import 'identity/data/identity_repository.dart';

class Collaboration extends ConsumerStatefulWidget {
  const Collaboration(this.family, {super.key});
  final String family;
  @override
  ConsumerState<Collaboration> createState() => _AlbumState();
}

class _AlbumState extends ConsumerState<Collaboration>
    with WidgetsBindingObserver {
  final session = IdentityRepository.sessionRevision.value;
  final home = IdentityRepository.receiptScope.value;
  late final repo = ref.read(identityProvider);
  String album = '宝宝', notice = '', selected = '', draft = '';
  AlbumBoard? board;
  MemoryImage? image;
  bool busy = false, picking = false;
  int epoch = 0;
  Timer? timer;
  bool get active =>
      mounted &&
      session == IdentityRepository.sessionRevision.value &&
      home == IdentityRepository.receiptScope.value &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(lock);
    IdentityRepository.receiptScope.addListener(lock);
    load();
  }

  void clear() {
    epoch++;
    timer?.cancel();
    image?.evict();
    image = null;
    board = null;
    selected = draft = '';
    busy = false;
  }

  void lock() {
    clear();
    setState(() => notice = '请重新核对账号和家庭');
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (picking) return;
    if (state != AppLifecycleState.resumed) {
      lock();
    } else if (active) {
      load();
    }
  }

  @override
  void dispose() {
    clear();
    IdentityRepository.sessionRevision.removeListener(lock);
    IdentityRepository.receiptScope.removeListener(lock);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<AlbumBoard> request(AlbumAction a) => repo
      .authenticated((api, t) => api.collaboration(a, t))
      .timeout(const Duration(seconds: 8));

  Future<void> load({
    String action = '',
    AlbumRoom? room,
    AlbumEntry? entry,
    String source = '',
    String reader = '',
    int rights = 0,
    int position = 0,
  }) async {
    if (!active || busy) return;
    final query = AlbumAction(family: widget.family, album: album);
    final change = AlbumAction(
      family: widget.family,
      album: album,
      room: room?.room ?? '',
      revision: room?.revision ?? 0,
      entry: entry?.entry ?? '',
      action: action,
      source: source,
      reader: room?.reader ?? reader,
      rights: rights,
      position: position,
      message: draft,
    );
    clear();
    final id = epoch;
    setState(() {
      busy = true;
      notice = '';
    });
    void guard() {
      if (!active || id != epoch) throw StateError('身份变化');
    }

    try {
      if (action == 'preview') {
        final photo = await repo
            .authenticated(
              (api, t) => api.familyGroupImage(
                GroupRequest(family: widget.family, source: source),
                t,
              ),
            )
            .timeout(const Duration(seconds: 8));
        guard();
        final latest = await request(query);
        guard();
        if (!latest.sources.any((s) => s.ref == source) ||
            !latest.rooms.any(
              (r) => r.room == room!.room && r.revision == room.revision,
            )) {
          throw StateError('范围变化');
        }
        setState(() {
          board = latest;
          selected = room!.room + source;
          image = MemoryImage(base64Decode(photo.image));
          busy = false;
        });
        watch(id);
        return;
      }
      final result = await request(change);
      guard();
      var latest = result;
      Future<void> check() async {
        guard();
        latest = await request(query);
        guard();
        if (!latest.rooms.any(
          (r) =>
              r.room == room!.room &&
              r.revision == room.revision &&
              r.entries.any((e) => e.entry == entry!.entry),
        )) {
          throw StateError('分享已更新');
        }
      }

      if (action == 'download') {
        final bytes = base64Decode(result.image);
        final ok = await saveMovie(
          check: check,
          choose: () async {
            picking = true;
            try {
              final chosen =
                  await clipChannel.invokeMethod<bool>('pickStories') == true;
              for (int i = 0; i < 50 && mounted && !active; i++) {
                await Future<void>.delayed(const Duration(milliseconds: 50));
              }
              return chosen;
            } finally {
              picking = false;
            }
          },
          write: () async {
            guard();
            await clipChannel.invokeMethod<void>('writeStory', {
              'name': bytes.first == 137 ? 'Copy.png' : 'Copy.jpg',
              'bytes': bytes,
              'append': false,
            });
          },
          finish: (keep) =>
              clipChannel.invokeMethod<void>('finishStories', keep),
        );
        guard();
        notice = ok ? '已下载预览图，已保存的副本无法收回' : '已取消';
      } else if (action == 'view') {
        await check();
        image = MemoryImage(base64Decode(result.image));
        selected = entry!.entry;
      }
      setState(() {
        board = latest;
        busy = false;
      });
      watch(id);
    } catch (_) {
      if (mounted && epoch == id) {
        clear();
        setState(() => notice = '未能核对权限或操作结果，请联网刷新后确认');
      }
    }
  }

  void watch(int id) {
    timer = Timer(const Duration(seconds: 5), () async {
      try {
        final next = await request(
          AlbumAction(family: widget.family, album: album),
        );
        if (!active || id != epoch) return;
        if (jsonEncode(next.toJson()) != jsonEncode(board!.toJson())) {
          clear();
          setState(() {
            board = next;
            notice = '相册已更新';
          });
        }
        watch(epoch);
      } catch (_) {
        if (mounted && id == epoch) lock();
      }
    });
  }

  static const labels = ['上传', '下载', '点赞', '评论'];
  @override
  Widget build(BuildContext context) {
    final b = board;
    return Scaffold(
      appBar: AppBar(
        title: const Text('相册协作'),
        actions: [
          IconButton(
            tooltip: '刷新相册',
            onPressed: busy ? null : () => load(),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 8,
              children: [
                for (final a in ['宝宝', '婚礼', '旅行'])
                  ChoiceChip(
                    label: Text(a),
                    selected: album == a,
                    onSelected: busy
                        ? null
                        : (_) {
                            album = a;
                            load();
                          },
                  ),
              ],
            ),
            if (busy) const LinearProgressIndicator(),
            if (notice.isNotEmpty) Text(notice),
            if (!busy && b == null)
              TextButton(onPressed: () => load(), child: const Text('重新核对相册')),
            if (b != null) ...[
              const Text('每本仅两人可见。创建者管理本相册，四项权限默认关闭。下载仅保存预览，副本无法收回。'),
              for (final p in b.people)
                if (!b.rooms.any((r) => r.admin && r.reader == p.ref))
                  OutlinedButton(
                    onPressed: () => load(action: 'grant', reader: p.ref),
                    child: Text('与 ${p.name} 新建相册'),
                  ),
              if (b.rooms.isEmpty) const Text('暂无协作相册'),
              for (final r in b.rooms) ...[
                const Divider(),
                Text(
                  '${b.people.firstWhere((p) => p.ref == r.reader).name} · ${r.admin ? "我管理" : "对方管理"}',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                Wrap(
                  spacing: 6,
                  children: [
                    for (int i = 0; i < 4; i++)
                      FilterChip(
                        label: Text(labels[i]),
                        selected: r.rights & (1 << i) != 0,
                        onSelected: r.admin
                            ? (_) => load(
                                action: 'grant',
                                room: r,
                                rights: r.rights ^ (1 << i),
                              )
                            : null,
                      ),
                  ],
                ),
                if (r.admin || r.rights & 1 != 0) ...[
                  if (b.sources.isEmpty) const Text('暂无可上传的本人日记照片'),
                  for (final s in b.sources) ...[
                    TextButton(
                      onPressed: () =>
                          load(action: 'preview', room: r, source: s.ref),
                      child: Text('核对 ${s.name}'),
                    ),
                    if (selected == r.room + s.ref && image != null) ...[
                      Image(image: image!, height: 180),
                      FilledButton(
                        onPressed: () =>
                            load(action: 'upload', room: r, source: s.ref),
                        child: Text('确认上传到$album'),
                      ),
                    ],
                  ],
                ],
                for (final e in r.entries) ...[
                  Text(e.mine ? '我的分享' : '对方的分享'),
                  if (selected == e.entry && image != null)
                    Image(image: image!, height: 180),
                  Wrap(
                    children: [
                      TextButton(
                        onPressed: () =>
                            load(action: 'view', room: r, entry: e),
                        child: const Text('查看照片'),
                      ),
                      if (r.admin || r.rights & 2 != 0)
                        TextButton(
                          onPressed: () =>
                              load(action: 'download', room: r, entry: e),
                          child: const Text('下载预览'),
                        ),
                      TextButton(
                        onPressed: r.admin || r.rights & 4 != 0
                            ? () => load(action: 'like', room: r, entry: e)
                            : null,
                        child: Text('${e.liked ? "取消赞" : "赞"} · ${e.likes}'),
                      ),
                      if (e.mine || r.admin)
                        TextButton(
                          onPressed: () => load(
                            action: e.mine ? 'withdraw' : 'remove',
                            room: r,
                            entry: e,
                          ),
                          child: Text(e.mine ? '撤回我的分享' : '移出本相册'),
                        ),
                    ],
                  ),
                  for (final (index, n) in e.comments.indexed)
                    Row(
                      children: [
                        Expanded(child: Text(n.text)),
                        if (r.admin)
                          TextButton(
                            onPressed: () => load(
                              action: 'remove_comment',
                              room: r,
                              entry: e,
                              position: index,
                            ),
                            child: const Text('移除评论'),
                          ),
                      ],
                    ),
                  if (r.admin || r.rights & 8 != 0)
                    TextField(
                      key: ValueKey(e.entry),
                      maxLength: 160,
                      decoration: const InputDecoration(labelText: '写评论，回车发送'),
                      onSubmitted: (s) {
                        if (s.trim().isNotEmpty) {
                          draft = s;
                          load(action: 'comment', room: r, entry: e);
                        }
                      },
                    ),
                ],
                if (r.admin)
                  TextButton(
                    onPressed: () async {
                      final id = epoch;
                      final close = await showDialog<bool>(
                        context: context,
                        builder: (ctx) => AlertDialog(
                          title: const Text('撤销协作？'),
                          content: const Text('本册分享和互动将清空，双方原件不受影响。'),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.pop(ctx, false),
                              child: const Text('取消'),
                            ),
                            TextButton(
                              onPressed: () => Navigator.pop(ctx, true),
                              child: const Text('确认撤销'),
                            ),
                          ],
                        ),
                      );
                      if (close == true && id == epoch && active) {
                        await load(action: 'close', room: r);
                      }
                    },
                    child: const Text('撤销协作并清空本册分享'),
                  ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

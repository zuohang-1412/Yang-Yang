import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../api/client.g.dart';
import 'identity/data/identity_repository.dart';

class FamilyGroupsButton extends StatelessWidget {
  const FamilyGroupsButton(this.family, {super.key});
  final String family;
  @override
  Widget build(BuildContext context) => TextButton.icon(
    icon: const Icon(Icons.groups_outlined),
    label: const Text('亲友空间'),
    onPressed: () => Navigator.push(
      context,
      MaterialPageRoute<void>(builder: (_) => _Groups(family)),
    ),
  );
}

class _Groups extends ConsumerStatefulWidget {
  const _Groups(this.family);
  final String family;
  @override
  ConsumerState<_Groups> createState() => _State();
}

class _State extends ConsumerState<_Groups> with WidgetsBindingObserver {
  final session = IdentityRepository.sessionRevision.value;
  final home = IdentityRepository.receiptScope.value;
  late final repo = ref.read(identityProvider);
  GroupBoard? board;
  MemoryImage? image;
  Timer? timer;
  int epoch = 0, side = 0;
  bool busy = false;
  String reader = '', album = '宝宝', notice = '', source = '', ticket = '';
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
    source = '';
    ticket = '';
    busy = false;
  }

  void lock() {
    clear();
    setState(() {
      board = null;
      reader = '';
      notice = '请重新核对身份与家庭';
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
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

  Future<GroupBoard> request(GroupRequest body) => repo
      .authenticated((a, t) => a.familyGroups(body, t))
      .timeout(const Duration(seconds: 8));
  GroupRequest get query => GroupRequest(family: widget.family);
  void failed(int id) {
    if (!active || id != epoch) return;
    lock();
    setState(() => notice = '未能确认访问权限或操作结果。请联网刷新后核对。');
  }

  Future<void> load([GroupRequest? change]) async {
    if (!active || busy) return;
    clear();
    final id = epoch;
    setState(() {
      busy = true;
      notice = '';
      board = null;
    });
    try {
      final data = await request(change ?? query);
      if (!active || id != epoch) return;
      setState(() {
        board = data;
        busy = false;
        if (!data.groups[side].people.any((p) => p.ref == reader)) reader = '';
      });
    } catch (_) {
      failed(id);
    }
  }

  Future<void> showImage({String item = '', String grant = ''}) async {
    if (!active || busy) return;
    clear();
    final id = epoch;
    setState(() {
      busy = true;
      notice = '';
    });
    try {
      final data = await repo
          .authenticated(
            (a, t) => a.familyGroupImage(
              GroupRequest(family: widget.family, source: item, ticket: grant),
              t,
            ),
          )
          .timeout(const Duration(seconds: 8));
      if (!active || id != epoch) return;
      final latest = await request(query);
      if (!active || id != epoch) return;
      if (grant.isNotEmpty
          ? !latest.received.any((x) => x.ticket == grant)
          : latest.groups[side].revision != board!.groups[side].revision ||
                !latest.sources.any(
                  (s) =>
                      s.ref == item && s.candidates.any((p) => p.ref == reader),
                )) {
        failed(id);
        return;
      }
      setState(() {
        board = latest;
        image = MemoryImage(base64Decode(data.image));
        busy = false;
        source = item;
        ticket = grant;
      });
      if (grant.isNotEmpty) watch(id);
    } catch (_) {
      failed(id);
    }
  }

  void watch(int id) {
    timer = Timer(const Duration(seconds: 3), () async {
      try {
        final latest = await request(query);
        if (!active || id != epoch) return;
        if (!latest.received.any((x) => x.ticket == ticket)) {
          clear();
          setState(() {
            board = latest;
            notice = '分享已停止';
          });
          return;
        }
        watch(id);
      } catch (_) {
        failed(id);
      }
    });
  }

  void choose(VoidCallback change) => setState(() {
    clear();
    notice = '';
    change();
  });
  @override
  Widget build(BuildContext context) {
    final b = board;
    final g = b?.groups[side];
    final person = g?.people.where((p) => p.ref == reader).firstOrNull;
    void act(String action, {String who = '', String grant = ''}) => load(
      GroupRequest(
        family: widget.family,
        side: g!.side,
        revision: g.revision,
        action: action,
        reader: who,
        album: album,
        source: source,
        ticket: grant,
      ),
    );
    return Scaffold(
      appBar: AppBar(
        title: const Text('亲友空间'),
        actions: [
          IconButton(
            onPressed: busy ? null : () => load(),
            icon: const Icon(Icons.refresh),
            tooltip: '刷新授权',
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (busy) const LinearProgressIndicator(),
            if (notice.isNotEmpty) ...[
              Text(notice),
              TextButton(onPressed: () => load(), child: const Text('重新核对')),
            ],
            if (b != null && g != null) ...[
              Text('收到的分享', style: Theme.of(context).textTheme.titleMedium),
              if (b.received.isEmpty) const Text('暂无分享'),
              for (final t in b.received) ...[
                ListTile(
                  title: Text('查看${t.album}'),
                  leading: const Icon(Icons.photo_outlined),
                  onTap: () => showImage(grant: t.ticket),
                ),
                if (ticket == t.ticket && image != null)
                  Image(image: image!, height: 200),
              ],
              if (b.people.isNotEmpty ||
                  b.groups.any((s) => s.people.isNotEmpty)) ...[
                const Divider(),
                Text('亲友分组', style: Theme.of(context).textTheme.titleLarge),
                const Text('加入只建立名单，不开放旧照片。移除后停止本组分享，其他组和单独授权保留。'),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final (i, s) in b.groups.indexed)
                      ChoiceChip(
                        label: Text(s.side),
                        selected: side == i,
                        onSelected: (_) => choose(() {
                          side = i;
                          reader = '';
                        }),
                      ),
                  ],
                ),
                for (final p in b.people.where(
                  (p) => !g.people.any((r) => r.ref == p.ref),
                ))
                  ListTile(
                    title: Text(p.name),
                    trailing: TextButton(
                      onPressed: () => act('join', who: p.ref),
                      child: Text(g.people.isEmpty ? '建组并加入' : '加入'),
                    ),
                  ),
                for (final p in g.people)
                  ListTile(
                    selected: reader == p.ref,
                    title: Text(p.name),
                    subtitle: const Text('按此人预览'),
                    onTap: () => choose(() => reader = p.ref),
                    trailing: TextButton(
                      onPressed: () => act('remove', who: p.ref),
                      child: const Text('移除'),
                    ),
                  ),
                if (person != null) ...[
                  Text(
                    '仅给 ${person.name} 看',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  for (final t in g.shared.where((t) => t.reader == reader))
                    ListTile(
                      title: Text('已分享 · ${t.album}'),
                      subtitle: Text(t.label),
                      trailing: TextButton(
                        onPressed: () => act('withdraw', grant: t.ticket),
                        child: const Text('撤回'),
                      ),
                    ),
                  const Text('从已同步的本人照片或作品集逐件选择。只分享预览图，不含正文或原件。'),
                  Wrap(
                    spacing: 6,
                    children: [
                      for (final name in ['宝宝', '婚礼', '旅行', '孩子作品'])
                        ChoiceChip(
                          label: Text(name),
                          selected: album == name,
                          onSelected: (_) => choose(() => album = name),
                        ),
                    ],
                  ),
                  if (!b.sources.any(
                    (s) =>
                        s.artwork == (album == '孩子作品') &&
                        s.candidates.any((p) => p.ref == reader),
                  ))
                    const Text('暂无可分享的内容'),
                  for (final s in b.sources.where(
                    (s) =>
                        s.artwork == (album == '孩子作品') &&
                        s.candidates.any((p) => p.ref == reader),
                  )) ...[
                    ListTile(
                      title: Text(s.label),
                      trailing: const Text('预览'),
                      onTap: () => showImage(item: s.ref),
                    ),
                    if (source == s.ref && image != null) ...[
                      Image(image: image!, height: 200),
                      Text('${g.side} · ${person.name} · $album'),
                      FilledButton(
                        onPressed: () => act('publish', who: reader),
                        child: const Text('确认给此人看'),
                      ),
                    ],
                  ],
                ],
              ],
            ],
          ],
        ),
      ),
    );
  }
}

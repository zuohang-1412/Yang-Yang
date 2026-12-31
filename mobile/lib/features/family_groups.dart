import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../api/client.g.dart';
import '../api/transport.dart';
import 'collaboration.dart';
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
  String stopToken = '';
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
    stopToken = '';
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
        if (data.groups.isEmpty) {
          reader = '';
          board = null;
          stopToken = data.stopToken;
          notice = change?.action == 'stop_sharing'
              ? '已停止本人在这个家庭的亲友分享'
              : '亲友空间暂未开放。家庭身份、原件授权、撤回、导出和恢复都需要通过验收。';
          return;
        }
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
            board = latest.groups.isEmpty ? null : latest;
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

  Future<void> stopSharing() async {
    final id = epoch;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('停止本人的亲友分享？'),
        content: const Text(
          '清空这个家庭中本人设置的亲友名单和分享，撤销本人发出的网页链接，关闭本人创建的协作相册（相册内双方照片、点赞和评论一起移除），并连同相关互动撤回在他人相册上传的照片。无法收回已另存的副本。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('确认停止'),
          ),
        ],
      ),
    );
    if (confirmed == true && active && epoch == id) {
      await load(
        GroupRequest(
          family: widget.family,
          action: 'stop_sharing',
          stopToken: stopToken,
        ),
      );
    }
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
            if (!busy && stopToken.isNotEmpty)
              OutlinedButton(
                onPressed: stopSharing,
                child: const Text('停止本人的亲友分享'),
              ),
            if (b != null && g != null) ...[
              OutlinedButton(
                onPressed: busy
                    ? null
                    : () => Navigator.push(
                        context,
                        MaterialPageRoute<void>(
                          builder: (_) => Collaboration(widget.family),
                        ),
                      ),
                child: const Text('相册协作'),
              ),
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
                  _WebInvite(
                    key: ValueKey((person.ref, b)),
                    family: widget.family,
                    reader: person.ref,
                    tickets: b.groups
                        .expand((item) => item.shared)
                        .where((item) => item.reader == person.ref)
                        .toList(),
                    send: (body) =>
                        repo.authenticated((a, t) => a.elderWeb(body, t)),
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

class _WebInvite extends StatefulWidget {
  const _WebInvite({
    super.key,
    required this.family,
    required this.reader,
    required this.tickets,
    required this.send,
  });
  final String family, reader;
  final List<GroupTicket> tickets;
  final Future<WebStatus> Function(WebRequest) send;
  @override
  State<_WebInvite> createState() => _WebInviteState();
}

class _WebInviteState extends State<_WebInvite> {
  final selected = <String>{}, rights = <String>{};
  static const labels = {
    'comment': '评论',
    'download': '下载预览图',
    'forward': '复制转发链接',
  };
  WebStatus? status;
  bool waiting = false;
  int minutes = 1440;
  String notice = '';
  Future<void> refresh([String action = '']) async {
    if (waiting) return;
    final request = WebRequest(
      family: widget.family,
      reader: widget.reader,
      tickets: selected.map((id) => WebEntry(text: id)).toList(),
      action: action,
      link: status?.link ?? '',
      minutes: minutes,
      comment: rights.contains('comment'),
      download: rights.contains('download'),
      forward: rights.contains('forward'),
    );
    setState(() {
      waiting = true;
      status = null;
      notice = '';
    });
    try {
      final data = await widget
          .send(request)
          .timeout(const Duration(seconds: 10));
      if (!mounted) return;
      setState(() {
        status = data;
        waiting = false;
        if (action == 'revoke') notice = '网页邀请已撤销';
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          waiting = false;
          notice = '未能核实邀请，请刷新后重试';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = status;
    return ExpansionTile(
      title: const Text('长辈网页查看'),
      onExpansionChanged: (open) {
        if (open) refresh();
      },
      children: [
        const Text('仅受邀人用已有手机号和密码验证后可看。家人可协助核对，须本人确认。网页不授予代记权限。'),
        if (waiting) const LinearProgressIndicator(),
        if (notice.isNotEmpty) Text(notice),
        if (data != null) ...[
          if (data.link.isEmpty) ...[
            const Text('从此人已获分享中选 1 至 20 项。之后新增的内容不会加入。'),
            for (final item in widget.tickets)
              CheckboxListTile(
                title: Text(item.album),
                subtitle: Text(item.label),
                value: selected.contains(item.ticket),
                onChanged: (v) => setState(() {
                  if (v == true) {
                    selected.add(item.ticket);
                  } else {
                    selected.remove(item.ticket);
                  }
                }),
              ),
            for (final entry in labels.entries)
              SwitchListTile(
                title: Text(entry.value),
                value: rights.contains(entry.key),
                onChanged: (v) => setState(() {
                  if (v) {
                    rights.add(entry.key);
                  } else {
                    rights.remove(entry.key);
                  }
                }),
              ),
            const Text('仅提供预览图。已下载的文件无法收回，转发链接不会授权他人。'),
            Wrap(
              children: [
                for (final e in const {
                  60: '1 小时',
                  1440: '1 天',
                  10080: '7 天',
                  43200: '30 天',
                }.entries)
                  ChoiceChip(
                    label: Text(e.value),
                    selected: minutes == e.key,
                    onSelected: (_) => setState(() => minutes = e.key),
                  ),
              ],
            ),
            FilledButton(
              onPressed: selected.isEmpty || selected.length > 20
                  ? null
                  : () => refresh('create'),
              child: Text('生成专属链接（${selected.length} 项）'),
            ),
          ] else ...[
            Text('截止 ${DateTime.parse(data.expires).toLocal()}'),
            Text(
              [
                '查看',
                ...data.rights.map((r) => labels[r.text] ?? ''),
              ].join(' · '),
            ),
            TextButton(
              onPressed: () async {
                final url = Transport.endpoint(
                  Transport.origin,
                  '/elder',
                ).replace(fragment: data.link);
                await Clipboard.setData(ClipboardData(text: url.toString()));
                if (mounted) setState(() => notice = '已复制，请仅交给受邀人');
              },
              child: const Text('复制专属链接'),
            ),
            TextButton(
              onPressed: () => refresh('revoke'),
              child: const Text('撤销网页邀请'),
            ),
          ],
          const Text('访问记录与留言（UTC）'),
          if (data.events.isEmpty) const Text('暂无访问'),
          for (final event in data.events.reversed) Text(event.text),
        ],
        TextButton(
          onPressed: waiting ? null : () => refresh(),
          child: const Text('刷新邀请与记录'),
        ),
      ],
    );
  }
}

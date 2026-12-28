import 'dart:async';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart';

import 'dart:convert';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../api/client.g.dart';
import 'identity/data/identity_repository.dart';
import 'interests.dart' show validRecording;
import 'reminders.dart' show vault;

Future<XFile?> Function(String)? giftPicker;
const kinds = ['影像', '成长里程碑', '身高体重变化', '家书', '语音', '视频'];
bool validGiftText(String kind, String text) {
  if (kind == '身高体重变化') {
    final pair = RegExp(
      r'^(\d{1,3}(?:\.\d+)?)/(\d{1,3}(?:\.\d+)?) → (\d{1,3}(?:\.\d+)?)/(\d{1,3}(?:\.\d+)?)$',
    ).firstMatch(text);
    return pair != null &&
        [1, 2, 3, 4].every((i) => double.parse(pair[i]!) > 0);
  }
  return ['家书', '成长里程碑'].contains(kind) && text.trim().isNotEmpty;
}

Map<String, List<T>> giftYears<T>(
  Iterable<T> entries,
  String Function(T) date,
) {
  final sorted = entries.toList()..sort((a, b) => date(a).compareTo(date(b)));
  final result = <String, List<T>>{};
  for (final entry in sorted) {
    (result[date(entry).substring(0, 4)] ??= []).add(entry);
  }
  return result;
}

class FamilyGift extends StatefulWidget {
  const FamilyGift(this.repo, this.owner, {super.key});
  final IdentityRepository repo;
  final String owner;
  @override
  State<FamilyGift> createState() => _FamilyGiftState();
}

class _FamilyGiftState extends State<FamilyGift> with WidgetsBindingObserver {
  final session = IdentityRepository.sessionRevision.value;
  final body = TextEditingController();
  final date = TextEditingController(
    text: DateTime.now().toIso8601String().substring(0, 10),
  );
  List<GiftNotice> notices = [];
  GiftReceipt? preview;
  List<GiftNotice> archives = [];
  final picks = <String>{};
  Timer? verification;
  bool annual = false;
  void hidePreview() {
    annual = false;
    picks.clear();
    verification?.cancel();
    preview = null;
  }

  void watchPreview(
    GiftNotice notice,
    Future<GiftReceipt> Function(String) request,
  ) {
    final id = epoch;
    bool visible() => current && epoch == id && preview?.ref == notice.ref;
    verification = Timer(const Duration(seconds: 4), () async {
      if (!visible()) return;
      try {
        await request('check').timeout(const Duration(seconds: 3));
        if (visible()) watchPreview(notice, request);
      } catch (_) {
        if (visible()) {
          setState(() {
            hidePreview();
            notices = notices.where((n) => n.ref != notice.ref).toList();
            message = '无法核实邀请，已关闭预览';
          });
        }
      }
    });
  }

  String confirmed = '';
  String get signature => jsonEncode([
    event,
    (chosen.keys.toList()..sort()).map((k) => [k, chosen[k]]).toList(),
  ]);
  List<GiftHome> homes = [];
  List<GiftItem> items = [];
  GiftHome? home;
  GiftMember? target;
  String subject = '';
  final people = <String>{};
  final chosen = <String, String>{};
  final pages = <String, String>{};
  String kind = kinds.first, event = '成年', message = '';
  int epoch = 0;
  bool busy = false;
  String get prefix =>
      'gift.v1.${widget.owner}.${home!.familyId}.${target!.ref}';
  bool get current =>
      mounted && session == IdentityRepository.sessionRevision.value;
  @override
  void initState() {
    super.initState();
    IdentityRepository.sessionRevision.addListener(reset);
    WidgetsBinding.instance.addObserver(this);
    refresh();
  }

  void reset() {
    epoch++;
    if (!mounted) return;
    setState(() {
      archives = [];
      notices = [];
      homes = [];
      items = [];
      home = null;
      target = null;
      busy = false;
      clear();
      message = '请重新核对家庭和授权';
    });
  }

  void clear() {
    confirmed = '';
    hidePreview();
    chosen.clear();
    pages.clear();
    subject = '';
    people.clear();
    body.clear();
    kind = kinds.first;
    date.text = DateTime.now().toIso8601String().substring(0, 10);
    event = '成年';
    message = '';
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      reset();
    }
  }

  @override
  void dispose() {
    hidePreview();
    IdentityRepository.sessionRevision.removeListener(reset);
    WidgetsBinding.instance.removeObserver(this);
    body.dispose();
    date.dispose();
    super.dispose();
  }

  Future<void> run(Future<void> Function(bool Function()) action) async {
    if (!current || busy) return;
    final id = ++epoch;
    bool live() => current && epoch == id;
    setState(() {
      hidePreview();
      busy = true;
      message = '';
      pages.clear();
    });
    try {
      await action(live);
    } catch (_) {
      if (live()) {
        archives = [];
        notices = [];
        items = [];
        chosen.clear();
        pages.clear();
        message = '资料、名单或授权已变化，请刷新后重新选择';
      }
    } finally {
      if (live()) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  Future<void> refresh() => run((live) async {
    final data = await widget.repo.authenticatedOwner(
      widget.owner,
      (api, t) async => api.giftBoard(t),
    );
    if (!live()) return;
    archives = data.archives;
    notices = data.invitations;
    homes = data.homes;
    items = data.items;
    home = homes.where((h) => h.familyId == home?.familyId).firstOrNull;
    target = home?.people.where((p) => p.ref == target?.ref).firstOrNull;
    if (target == null) {
      clear();
    } else {
      chosen.removeWhere(
        (d, s) => !items.any(
          (i) =>
              i.mine &&
              i.family == home?.familyId &&
              i.recipient == target?.ref &&
              i.digest == d &&
              i.ready &&
              i.stamp == s,
        ),
      );
    }
  });
  Future<void> select(GiftMember p) => run((live) async {
    clear();
    target = p;
    final saved = await vault.read(key: '$prefix.draft');
    if (!live() || saved == null) return;
    final data = jsonDecode(saved);
    event = data['event'];
    final entries = Map<String, String>.from(data['entries']);
    for (final i in items) {
      if (i.mine &&
          i.family == home?.familyId &&
          i.ready &&
          i.recipient == p.ref &&
          entries[i.digest] == i.stamp) {
        chosen[i.digest] = i.stamp;
      }
    }
    if (data['confirmed'] == true && chosen.length == entries.length) {
      confirmed = signature;
    }
    message = chosen.length == entries.length
        ? (data['confirmed'] == true ? '已确认选礼，尚未发送' : '已恢复本机草稿')
        : '授权发生变化，请重新选材';
  });
  Future<void> submit(GiftAction action) async {
    await run((live) async {
      await widget.repo.authenticatedOwner(
        widget.owner,
        (api, t) => api.giftAction(action, t),
      );
    });
    if (current && message.isEmpty) await refresh();
  }

  Future<void> register() async {
    await run((live) async {
      final key = prefix;
      final type = kind;
      if (type == '身高体重变化' && subject.isEmpty) {
        message = '请选择被记录人';
        return;
      }
      final day = date.text.trim();
      final refs = people.map((r) => GiftPerson(ref: r)).toList();
      var text = body.text.trim();
      var bytes = utf8.encode(text);
      if (['影像', '语音', '视频'].contains(type)) {
        final f =
            await (giftPicker?.call(type) ??
                openFile(
                  acceptedTypeGroups: [
                    XTypeGroup(
                      label: type,
                      extensions: type == '视频'
                          ? ['mp4']
                          : type == '影像'
                          ? ['png', 'jpg', 'jpeg']
                          : ['wav'],
                      uniformTypeIdentifiers: type == '视频'
                          ? ['public.mpeg-4']
                          : type == '影像'
                          ? ['public.png', 'public.jpeg']
                          : ['com.microsoft.waveform-audio'],
                    ),
                  ],
                ));
        if (!live() || f == null) return;
        if (await f.length() > 1048576) throw FormatException();
        bytes = await f.readAsBytes();
        if (type == '视频') {
          if (bytes.length < 32 ||
              ascii.decode(bytes.sublist(4, 8)) != 'ftyp') {
            throw FormatException();
          }
        } else if (type == '语音') {
          if (!validRecording(bytes)) throw FormatException();
        } else {
          final codec = await ui.instantiateImageCodec(bytes, targetWidth: 240);
          try {
            final frame = await codec.getNextFrame();
            frame.image.dispose();
          } finally {
            codec.dispose();
          }
        }
        text = base64Encode(bytes);
      } else if (!validGiftText(type, text)) {
        message = '请填写完整的原始记录';
        return;
      }
      if (!live()) return;
      final digest = sha256.convert(bytes).toString();
      final request = GiftAction(
        family: home!.familyId,
        recipient: target!.ref,
        digest: digest,
        subject: type == '身高体重变化' ? subject : '',
        action: 'register',
        people: refs,
        kind: type,
        occurred: day,
      );
      await vault.write(key: '$key.$digest', value: text);
      if (!live()) return;
      await widget.repo.authenticatedOwner(
        widget.owner,
        (api, t) => api.giftAction(request, t),
      );
      if (live()) {
        body.clear();
        subject = '';
        people.clear();
      }
    });
    if (current && message.isEmpty) await refresh();
  }

  Future<void> review(String mode) => run((live) async {
    final key = prefix;
    final selection = Map.of(chosen);
    final originals = <String, String>{};
    for (final i in items.where(
      (i) =>
          i.mine &&
          i.family == home?.familyId &&
          i.recipient == target!.ref &&
          selection.containsKey(i.digest),
    )) {
      final raw = await vault.read(key: '$key.${i.digest}');
      if (!live()) return;
      if (raw == null ||
          sha256
                  .convert(
                    ['影像', '语音', '视频'].contains(i.kind)
                        ? base64Decode(raw)
                        : utf8.encode(raw),
                  )
                  .toString() !=
              i.digest) {
        throw StateError('source');
      }
      originals[i.digest] = raw;
    }
    if (originals.length != selection.length) throw StateError('missing');
    final request = GiftReview(
      family: home!.familyId,
      recipient: target!.ref,
      confirm: mode == '确认',
      entries: selection.entries
          .map((e) => GiftSelection(digest: e.key, stamp: e.value))
          .toList(),
    );
    final result = await widget.repo.authenticatedOwner(
      widget.owner,
      (api, t) => api.reviewGift(request, t),
    );
    if (!live()) return;
    if (result.items.length != selection.length ||
        result.items.any((i) => selection[i.digest] != i.stamp)) {
      throw StateError('changed');
    }
    if (mode == '发送') {
      if (confirmed != signature) throw StateError('selection');
      await widget.repo.authenticatedOwner(
        widget.owner,
        (api, t) => api.giftInvite(
          GiftInvite(
            family: request.family,
            recipient: request.recipient,
            action: 'send',
            event: event,
            entries: [
              for (final e in request.entries)
                GiftUpload(
                  digest: e.digest,
                  stamp: e.stamp,
                  value: originals[e.digest]!,
                ),
            ],
          ),
          t,
        ),
      );
      if (!live()) return;
      await reloadNotices(live);
      if (live()) message = '已处理发送请求。同一组选礼不会重复邀请。';
      return;
    }
    if (mode == '预览' || mode == '整理') {
      annual = mode == '整理';
      pages.addAll(originals);
      return;
    }
    await vault.write(
      key: '$key.draft',
      value: jsonEncode({
        'event': event,
        'entries': selection,
        'confirmed': request.confirm,
      }),
    );
    if (live()) confirmed = request.confirm ? signature : '';
    if (live()) message = request.confirm ? '已确认选礼，尚未发送' : '已存本机草稿';
  });
  Future<void> reloadNotices(bool Function() live) async {
    final data = await widget.repo.authenticatedOwner(
      widget.owner,
      (api, t) => api.giftBoard(t),
    );
    if (live()) {
      notices = data.invitations;
      archives = data.archives;
    }
  }

  Future<void> respond(GiftNotice n, String action) {
    final proof = preview?.proof ?? '';
    final selected = picks.join(',');
    picks.clear();
    return run((live) async {
      Future<GiftReceipt> request(String verb) =>
          widget.repo.authenticatedOwner(
            widget.owner,
            (api, t) => api.giftInvite(
              GiftInvite(
                family: n.family,
                recipient: n.recipient,
                ref: n.ref,
                action: verb,
                selected: verb == 'accept' ? selected : '',
                proof: verb == 'accept' ? proof : '',
              ),
              t,
            ),
          );
      final result = await request(action);
      if (!live()) return;
      if (action == 'archive') {
        preview = result;
        return;
      }
      if (action == 'view') {
        await request('check').timeout(const Duration(seconds: 3));
        if (live() && result.ref == n.ref) {
          preview = result;
          watchPreview(n, request);
        }
        return;
      }
      await reloadNotices(live);
      if (live()) {
        message = switch (action) {
          'accept' => '已收入本人档案，原件和代管状态不变',
          'later' => '已暂缓，随时可回来查看',
          'decline' => '已拒收，不再提醒',
          _ => '已撤回邀请，原件保留',
        };
      }
    });
  }

  List<Widget> contents(bool selectable) => [
    for (final group
        in (annual
                ? giftYears(preview!.pages, (p) => p.occurred)
                : {'': preview!.pages})
            .entries) ...[
      if (annual) Text('${group.key}年 · ${group.value.length} 件'),
      for (final p in group.value) ...[
        Text('${p.occurred} · ${p.kind}'),
        Text('创作者 ${p.author} · 记录人 ${p.recorder}'),
        Text('来源 ${p.source}'),
        if (selectable)
          CheckboxListTile(
            title: Text('接收${p.kind}'),
            value: picks.contains(p.digest),
            onChanged: (v) => setState(() {
              if (v == true) {
                picks.add(p.digest);
              } else {
                picks.remove(p.digest);
              }
            }),
          ),
        if (p.kind == '影像')
          Image.memory(
            base64Decode(p.value),
            height: 180,
            errorBuilder: (_, _, _) => const Text('无法预览画面'),
          )
        else if (p.kind == '语音' || p.kind == '视频')
          ContributionPlayer(p.value, video: p.kind == "视频", key: ObjectKey(p))
        else
          Text(p.value),
      ],
    ],
  ];
  Widget invitation(GiftNotice n) => Card(
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${n.event} · ${n.outgoing ? "送给" : "来自"}${n.peer} · ${n.ref.substring(0, 8)}',
          ),
          if (n.envelope.isNotEmpty)
            Text('信封编号 ${n.envelope.substring(0, 8)} · ${n.due}'),
          if (n.withdrawn)
            const Text('邀请已撤回')
          else if (n.delivered)
            const Text('已交付')
          else if (n.outgoing) ...[
            const Text('待接收 · 不显示对方是否查看或答复。'),
            TextButton(
              onPressed: () => respond(n, 'withdraw'),
              child: const Text('撤回邀请'),
            ),
          ] else ...[
            TextButton(
              onPressed: () => respond(n, 'view'),
              child: Text(n.later ? '再看成长礼' : '预览成长礼'),
            ),
            if (preview?.ref == n.ref) ...[
              const Text('助手只在本机整理，不发给外部模型。预览不会保存副本。'),
              TextButton(
                onPressed: () => setState(() => annual = !annual),
                child: Text(annual ? '逐件查看' : '请助手按年整理'),
              ),
              ...contents(true),
              const Text('仅保存勾选的独立副本，其余内容将关闭。原件、可见范围和代管不变。'),
              FilledButton(
                onPressed: picks.isEmpty ? null : () => respond(n, 'accept'),
                child: Text('确认接收 ${picks.length} 件'),
              ),
              const Text('拒收后不能再查看这份邀请。不会改变档案管理或家庭关系。'),
              Wrap(
                children: [
                  TextButton(
                    onPressed: () => respond(n, 'later'),
                    child: const Text('稍后决定'),
                  ),
                  OutlinedButton(
                    onPressed: () => respond(n, 'decline'),
                    child: const Text('拒绝接收'),
                  ),
                ],
              ),
            ],
          ],
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final selected =
        items
            .where(
              (i) =>
                  i.mine &&
                  i.family == home?.familyId &&
                  i.recipient == target?.ref &&
                  chosen.containsKey(i.digest),
            )
            .toList()
          ..sort((a, b) => a.occurred.compareTo(b.occurred));
    return Scaffold(
      appBar: AppBar(
        title: const Text('家人选礼'),
        actions: [
          IconButton(
            onPressed: busy || !current ? null : refresh,
            icon: const Icon(Icons.refresh),
            tooltip: '刷新授权',
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: AbsorbPointer(
          absorbing: busy,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (busy) const LinearProgressIndicator(),
              if (message.isNotEmpty) Text(message),
              for (final a in archives.where(
                (a) => home == null || a.family == home?.familyId,
              )) ...[
                TextButton(
                  onPressed: () => respond(a, 'archive'),
                  child: Text('本人档案 · ${a.event} · ${a.ref.substring(0, 8)}'),
                ),
                if (preview?.ref == a.ref) ...contents(false),
              ],
              const Text('选择家庭查看成长礼。确认选礼后需另行发送邀请，收礼人可预览内容。'),
              for (final h in homes)
                ChoiceChip(
                  label: Text(h.name),
                  selected: h == home,
                  onSelected: (_) => setState(() {
                    clear();
                    home = h;
                    target = null;
                  }),
                ),
              for (final n in notices.where((n) => n.family == home?.familyId))
                invitation(n),
              if (home != null) ...[
                Wrap(
                  spacing: 8,
                  children: [
                    for (final p in home!.people.where((p) => !p.mine))
                      ChoiceChip(
                        label: Text('送给${p.name} · ${p.ref.substring(0, 8)}'),
                        selected: target == p,
                        onSelected: (_) => select(p),
                      ),
                  ],
                ),
                for (final i in items.where(
                  (i) => i.family == home!.familyId && !i.mine,
                ))
                  tile(i),
              ],
              if (target != null) ...[
                Wrap(
                  spacing: 8,
                  children: [
                    for (final e in ['成年', '毕业', '结婚', '其他纪念日'])
                      ChoiceChip(
                        label: Text(e),
                        selected: e == event,
                        onSelected: (_) => setState(() {
                          event = e;
                          pages.clear();
                        }),
                      ),
                  ],
                ),
                const Divider(),
                const Text(
                  '登记本人原创并记录的素材 · 勾选所有出镜人、资料涉及者与共同作者。相关人员可核对日期、类型、指纹和接收人。',
                ),
                Wrap(
                  spacing: 6,
                  children: [
                    for (final k in kinds)
                      ChoiceChip(
                        label: Text(k),
                        selected: kind == k,
                        onSelected: (_) => setState(() {
                          subject = '';
                          kind = k;
                          body.clear();
                        }),
                      ),
                  ],
                ),
                if (kind == '身高体重变化') ...[
                  const Text('请选择被记录人，健康资料须逐项单独同意'),
                  for (final p in home!.people)
                    ChoiceChip(
                      label: Text('被记录人 ${p.name} · ${p.ref.substring(0, 8)}'),
                      selected: subject == p.ref,
                      onSelected: (_) => setState(() {
                        subject = p.ref;
                      }),
                    ),
                ],
                TextField(
                  controller: date,
                  decoration: const InputDecoration(
                    labelText: '原始日期 YYYY-MM-DD',
                  ),
                ),
                if (!['影像', '语音', '视频'].contains(kind))
                  TextField(
                    controller: body,
                    maxLength: 2000,
                    decoration: InputDecoration(
                      labelText: kind == '身高体重变化'
                          ? '身高 cm/体重 kg，例如 120/24 → 127/26'
                          : kind,
                    ),
                  ),
                for (final p in home!.people.where((p) => !p.mine))
                  CheckboxListTile(
                    title: Text('涉及${p.name} · ${p.ref.substring(0, 8)}'),
                    value: people.contains(p.ref),
                    onChanged: (v) => setState(() {
                      if (v == true) {
                        people.add(p.ref);
                      } else {
                        people.remove(p.ref);
                      }
                    }),
                  ),
                OutlinedButton(
                  onPressed: register,
                  child: Text(
                    kind == '影像'
                        ? '选择原创照片'
                        : kind == '语音'
                        ? '选择原创 WAV'
                        : kind == '视频'
                        ? '选择原创 MP4'
                        : '登记原作',
                  ),
                ),
                const Divider(),
                const Text('逐人核对转交意愿 · 查看、下载或导出均不能代替转交'),
                for (final i in items.where(
                  (i) =>
                      i.mine &&
                      i.recipient == target!.ref &&
                      i.family == home!.familyId,
                ))
                  tile(i),
                if (selected.isNotEmpty) ...[
                  if (confirmed == signature && selected.first.bound)
                    FilledButton(
                      onPressed: () => review('发送'),
                      child: const Text('发送成长礼邀请'),
                    ),
                  if (!selected.first.bound)
                    const Text('收礼人暂无本人账号，仅存草稿，绑定后不会自动送出'),
                  Wrap(
                    children: [
                      TextButton(
                        onPressed: () => review('保存'),
                        child: const Text('保存草稿'),
                      ),
                      FilledButton(
                        onPressed: () => review('预览'),
                        child: const Text('预览回忆录'),
                      ),
                    ],
                  ),
                  const Text('助手只按年份整理已选且获准转交的原作，不向模型外发，也不会自动发送。'),
                  TextButton(
                    onPressed: () => review('整理'),
                    child: const Text('请助手整理草稿'),
                  ),
                  if (pages.isNotEmpty) ...[
                    Text(
                      '$event · 给${target!.name}',
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                    for (final group
                        in (annual
                                ? giftYears(selected, (i) => i.occurred)
                                : {'': selected})
                            .entries) ...[
                      if (annual)
                        Text('${group.key}年 · ${group.value.length} 件'),
                      for (final i in group.value) ...[
                        Text(
                          '${i.occurred} · ${i.kind} · 原作者与记录人 ${i.author} · 本机原作',
                        ),
                        if (i.kind == '影像')
                          Image.memory(
                            base64Decode(pages[i.digest]!),
                            height: 180,
                          )
                        else if (i.kind == '语音' || i.kind == '视频')
                          ContributionPlayer(
                            pages[i.digest]!,
                            video: i.kind == '视频',
                            key: ValueKey(i.digest),
                          )
                        else
                          Text(pages[i.digest]!),
                      ],
                    ],
                    if (selected.first.bound)
                      FilledButton(
                        onPressed: () => review('确认'),
                        child: const Text('确认选礼'),
                      ),
                  ],
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget tile(GiftItem i) {
    final self = i.signers.firstWhere((p) => p.mine);
    return Card(
      child: Column(
        children: [
          ListTile(
            title: Text(
              '${i.author} · ${i.creator.substring(0, 8)} → ${i.target} · ${i.recipient.substring(0, 8)} · ${i.kind}',
            ),
            subtitle: Text(
              '${i.measured.isEmpty ? '' : '被记录人 ${i.measured}\n'}${i.occurred} · ${i.digest.substring(0, 12)}\n${i.signers.map((p) => "${p.name} ${p.allowed ? "已同意" : "待核对"}").join("、")}',
            ),
          ),
          TextButton(
            onPressed: () => submit(
              GiftAction(
                creator: i.creator,
                family: i.family,
                recipient: i.recipient,
                digest: i.digest,
                action: self.allowed
                    ? 'revoke'
                    : i.measured.isEmpty
                    ? 'allow'
                    : 'healthAllow',
                stamp: i.stamp,
              ),
            ),
            child: Text(
              self.allowed
                  ? '撤销转交'
                  : i.measured.isEmpty
                  ? '同意转交'
                  : '单独同意健康资料转交',
            ),
          ),
          TextButton(
            onPressed: () => submit(
              GiftAction(
                creator: i.creator,
                family: i.family,
                recipient: i.recipient,
                digest: i.digest,
                action: self.exportAllowed ? 'revokeExport' : 'allowExport',
                stamp: i.stamp,
              ),
            ),
            child: Text(
              self.exportAllowed ? '撤销${i.kind}导出许可' : '单独同意导出${i.kind}',
            ),
          ),
          const Text('仅允许收礼人导出已接收的这一件。需每位相关人员同意，撤销无法收回已另存文件。'),
          if (i.mine && i.ready)
            CheckboxListTile(
              title: Text('选入${i.kind}'),
              value: chosen.containsKey(i.digest),
              onChanged: (v) => setState(() {
                pages.clear();
                if (v == true) {
                  chosen[i.digest] = i.stamp;
                } else {
                  chosen.remove(i.digest);
                }
              }),
            ),
        ],
      ),
    );
  }
}

class ContributionPlayer extends StatefulWidget {
  const ContributionPlayer(
    this.data, {
    super.key,
    this.video = false,
    this.mediaExtension,
  });
  final String? mediaExtension;
  final bool video;
  final String data;
  @override
  State<ContributionPlayer> createState() => ContributionPlayerState();
}

class ContributionPlayerState extends State<ContributionPlayer> {
  VideoPlayerController? player;
  Directory? dir;
  bool loading = false, failed = false;

  Future<void> play() async {
    if (loading) return;
    if (player != null) {
      await player!.play();
      return;
    }
    setState(() {
      loading = true;
      failed = false;
    });
    Directory? temp;
    VideoPlayerController? next;
    try {
      temp = await (await getTemporaryDirectory()).createTemp('gift-audio-');
      final file = await File(
        '${temp.path}/review.${switch (widget.mediaExtension) {
          'm4a' => 'm4a',
          'mov' => 'mov',
          _ => widget.video ? 'mp4' : 'wav',
        }}',
      ).writeAsBytes(base64Decode(widget.data));
      next = VideoPlayerController.file(file);
      await next.initialize();
      if (!mounted) return;
      player = next;
      dir = temp;
      await next.play();
    } catch (_) {
      failed = true;
    } finally {
      if (player != next || next == null) {
        await next?.dispose();
        await temp?.delete(recursive: true);
      }
      if (mounted) {
        setState(() {
          loading = false;
        });
      }
    }
  }

  @override
  void dispose() {
    final folder = dir;
    player?.dispose().then((_) async {
      await folder?.delete(recursive: true);
    });
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      TextButton(onPressed: loading ? null : play, child: const Text('播放核对')),
      if (failed) const Text('录音无法播放，请复核原件'),
      if (widget.video && player != null)
        AspectRatio(
          aspectRatio: player!.value.aspectRatio,
          child: VideoPlayer(player!),
        ),
      if (player != null)
        ValueListenableBuilder<VideoPlayerValue>(
          key: const Key('gift-playback'),
          valueListenable: player!,
          builder: (_, v, child) => Text(
            '${v.position.inMilliseconds} / ${v.duration.inMilliseconds} 毫秒',
          ),
        ),
    ],
  );
}

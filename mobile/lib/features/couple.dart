part of 'diary.dart';

class _Couple extends StatefulWidget {
  const _Couple(this.repo, this.home, this.row, this.active);
  final IdentityRepository repo;
  final LocalFamily home;
  final Map<String, dynamic>? row;
  final bool Function() active;
  @override
  State<_Couple> createState() => _CoupleState();
}

class _CoupleState extends State<_Couple> with WidgetsBindingObserver {
  late final scope = PhotoScope(
    family: widget.home.familyId,
    member: widget.home.member,
  );
  Uint8List? preview;
  bool broken = false;
  final attempts = <String, String>{};
  Future<void> prepare() async {
    final row = widget.row;
    if (row == null) return;
    try {
      final encoded = row['photo'] as String;
      if (row['photoHash'] != null &&
          sha256.convert(utf8.encode(encoded)).toString() != row['photoHash']) {
        throw const FormatException();
      }
      final bytes = await syncPreview(base64Decode(encoded));
      if (mounted) setState(() => preview = bytes);
    } catch (_) {
      if (mounted) setState(() => broken = true);
    }
  }

  CoupleBoard? board;
  PhotoFile? file;
  String? opened;
  String message = '正在核对伴侣权限';
  int epoch = 0;
  bool foreground = true, working = false, sent = false;
  Timer? timer;
  bool get active => mounted && foreground && widget.active();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(lock);
    prepare();
    run();
  }

  @override
  void dispose() {
    timer?.cancel();
    IdentityRepository.sessionRevision.removeListener(lock);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    if (foreground) {
      run();
    } else {
      lock();
    }
  }

  void lock() {
    epoch++;
    timer?.cancel();
    setState(() {
      board = null;
      opened = null;
      file = null;
      working = false;
      message = '已隐藏合影，请联网重新核对';
    });
  }

  Future<void> run({
    PhotoInfo? open,
    PhotoInfo? revoke,
    PhotoTarget? send,
  }) async {
    if (!active || working) return;
    timer?.cancel();
    final ticket = ++epoch;
    bool valid() => active && ticket == epoch;
    final previous = board;
    final action = send != null || revoke != null || open != null;
    if (action) {
      setState(() {
        working = true;
        opened = null;
        file = null;
      });
    }
    try {
      final result = await widget.repo
          .authenticated((api, token) async {
            if (!valid()) throw StateError('inactive');
            if (send != null || revoke != null) {
              final bytes = send == null ? null : preview!;
              if (!valid()) throw StateError('inactive');
              final saved = await api.changeCouple(
                CoupleChange(
                  family: scope.family,
                  member: scope.member,
                  relation: previous!.relation,
                  asset:
                      revoke?.asset ??
                      attempts.putIfAbsent(
                        '${previous.relation}/${send!.member}/${send.target}',
                        () => const Uuid().v4(),
                      ),
                  recipient: revoke?.recipient ?? send!.member,
                  target: revoke?.target ?? send!.target,
                  version: revoke?.version ?? 0,
                  access: send == null ? 'revoked' : 'preview',
                  digest: bytes == null ? revoke!.digest : photoDigest(bytes),
                  data: bytes == null ? '' : base64Encode(bytes),
                ),
                token,
              );
              if (send != null && valid()) {
                if (saved.sender != scope.member ||
                    saved.recipient != send.member ||
                    saved.target != send.target ||
                    saved.digest != photoDigest(bytes!) ||
                    saved.access != 'preview') {
                  throw const FormatException();
                }
                attempts['${previous.relation}/${send.member}/${send.target}'] =
                    saved.asset;
              }
            }
            PhotoFile? image;
            if (open != null) {
              image = await api.readCouple(
                PhotoRead(
                  family: scope.family,
                  member: scope.member,
                  asset: open.asset,
                  version: open.version,
                  kind: 'preview',
                ),
                token,
              );
              await verifyPhotoFile(image, open, false);
            }
            return (await api.coupleBoard(scope, token), image);
          })
          .timeout(const Duration(seconds: 3));
      if (!valid()) return;
      setState(() {
        working = false;
        board = result.$1;
        if (send != null) sent = true;
        if (open != null) {
          opened = open.asset;
          file = result.$2;
        }
        if (!board!.items.any(
          (i) => i.asset == opened && i.recipient == scope.member,
        )) {
          file = null;
          opened = null;
        }
        message = board!.relation.isEmpty
            ? '当前没有有效伴侣关系'
            : board!.items.isEmpty
            ? '暂无共享合影'
            : '';
      });
      timer = Timer(const Duration(seconds: 2), () => run());
    } catch (_) {
      if (valid()) lock();
    }
  }

  Iterable<Widget> contactRows(List<AlbumContact> contacts) sync* {
    const names = {
      'maternal_grandmother': '外婆',
      'maternal_grandfather': '外公',
      'paternal_grandmother': '奶奶',
      'paternal_grandfather': '爷爷',
    };
    final byMember = <String, List<AlbumContact>>{};
    for (final c in contacts) {
      (byMember[c.member] ??= []).add(c);
    }
    for (final group in byMember.values) {
      final c = group.first;
      final roles = group.map((r) => '${r.child}的${names[r.role]}').join('、');
      yield Text(
        '$roles · ${c.name} · ${c.member.substring(0, 8)} 已连接\n我发出的有效授权 ${c.sent} · 本机收到 ${c.received} · 已撤销 ${c.revoked}',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = board;
    final row = widget.row;
    return Scaffold(
      appBar: AppBar(title: const Text('两个人的合影')),
      body: ListView(
        padding: const EdgeInsets.all(18),
        children: [
          if (active) ...[
            Text('${widget.home.name} · ${scope.family.substring(0, 8)}'),
            const Text(
              '仅在线查看。停止我的共享会收回我发出的伴侣合影，解除关系会收回双方合影。独立同步的照片不受影响，已另存的副本无法收回。',
            ),
            if (message.isNotEmpty) Text(message),
            if (data != null) ...[
              if (data.ended)
                const Text('伴侣关系已解除，双方不能再互发照片、旧合影或视频。各自保留本人的日记、健康记录和影像原件。'),
              if (row != null && !sent) ...[
                if (data.devices.isEmpty)
                  const Text('没有可分享的伴侣设备')
                else if (preview == null)
                  Text(broken ? '照片校验失败，无法发送' : '正在生成预览')
                else ...[
                  StoryPhoto(
                    photo: base64Encode(preview!),
                    digest: null,
                    active: () => active,
                  ),
                  const Text('仅发送这张合影的预览，不含日记文字、时间或位置。删除日记不会撤回分享。请核对接收人和设备。'),
                  for (final d in data.devices)
                    FilledButton(
                      onPressed: working ? null : () => run(send: d),
                      child: Text(
                        '确认分享给 ${d.name} · ${d.member.substring(0, 8)} · ${d.device} ${d.target.substring(0, 8)}',
                      ),
                    ),
                ],
              ],
              for (final i in data.items)
                if (i.sender == scope.member)
                  ListTile(
                    title: Text(
                      '我分享的合影 #${i.asset.substring(0, 6)} · ${i.target.substring(0, 8)}',
                    ),
                    trailing: TextButton(
                      onPressed: working ? null : () => run(revoke: i),
                      child: const Text('撤回合影'),
                    ),
                  )
                else if (i.asset == opened && file != null)
                  Column(
                    children: [
                      StoryPhoto(
                        key: ValueKey(i.asset),
                        photo: file!.data,
                        digest: null,
                        active: () => active && opened == i.asset,
                      ),
                      TextButton(
                        onPressed: () => setState(() {
                          opened = null;
                          file = null;
                        }),
                        child: const Text('收起合影'),
                      ),
                    ],
                  )
                else
                  OutlinedButton(
                    onPressed: working ? null : () => run(open: i),
                    child: const Text('打开伴侣合影'),
                  ),
              if (row == null && (data.ended || data.relation.isNotEmpty)) ...[
                const Text('独立授权历史 · 在同步照片、同步视频中查看或撤回。家庭连接不会自动授权。'),
                if (data.contacts.isEmpty) const Text('本家暂无可核对的长辈连接'),
                if (data.contacts.isNotEmpty)
                  const Text('按本家成员统计照片和视频授权，同一人只计一次。'),
                ...contactRows(data.contacts),
              ],
            ],
            TextButton(
              onPressed: working ? null : () => run(),
              child: const Text('联网重新核对'),
            ),
          ] else
            const Text('合影已隐藏'),
        ],
      ),
    );
  }
}

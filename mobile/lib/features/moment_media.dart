part of 'diary.dart';

// Records, rather than generated DTOs, compare by value across board refreshes.
// Only the sender can use a private record ID. Older uploads have no such ID.
typedef _FamilyMedia = ({
  String family,
  String member,
  String name,
  String home,
  String kind,
  bool video,
  bool outgoing,
  String record,
  DateTime? time,
  String asset,
  String target,
  int version,
  String access,
  int size,
  String digest,
});

extension on _FamilyMedia {
  bool get original => access == 'original';
  bool get playable => video && (original || access == 'playback');
}

typedef _Destination = ({
  String family,
  String member,
  String home,
  PhotoTarget device,
});

typedef _MediaOptions = ({
  List<_FamilyMedia> items,
  List<_Destination> targets,
});

Future<_MediaOptions> _mediaForHome(
  IdentityRepository repo,
  String owner,
  String family,
  String member,
  String home, {
  String? session,
  bool photoTargets = false,
  bool recall = false,
}) async {
  final board = await repo.authenticatedOwner(
    owner,
    (api, t) => api.mediaBoard(
      MediaScope(
        family: family,
        member: member,
        recall: recall,
        photoTargets: photoTargets,
      ),
      t,
    ),
  );
  if (session != null && board.here != session) {
    throw const ApiFailure('session_changed');
  }
  return (
    items: [
      for (final item in board.items)
        if ((item.sender == member ||
                item.recipient == member && item.target == board.here) &&
            {'photo', 'video', 'couple'}.contains(item.kind) &&
            (item.access == 'preview' ||
                item.access == 'original' && item.kind != 'couple' ||
                item.access == 'playback' && item.kind == 'video'))
          (
            family: family,
            member: member,
            home: home,
            name: item.name,
            kind: item.kind,
            video: item.kind == 'video',
            outgoing: item.sender == member,
            record: item.sender == member ? item.record : '',
            time: DateTime.tryParse(item.time)?.toLocal(),
            asset: item.asset,
            target: item.target,
            version: item.version,
            access: item.access,
            size: item.size,
            digest: item.digest,
          ),
    ],
    targets: [
      for (final device in board.devices)
        if (device.member != member && device.target != board.here)
          (family: family, member: member, home: home, device: device),
    ],
  );
}

Future<List<_FamilyMedia>> _incomingMedia(
  IdentityRepository repo,
  String owner,
  List<LifeScope> scopes,
) async {
  final results = await Future.wait([
    for (final scope in scopes)
      if (scope.account == owner)
        _mediaForHome(
          repo,
          owner,
          scope.family,
          scope.member,
          scope.name,
          session: scope.session,
        ),
  ]);
  return results.expand((board) => board.items).toList();
}

SentMedia _sentKey(_FamilyMedia item) => SentMedia(
  family: item.family,
  member: item.member,
  kind: item.kind,
  asset: item.asset,
  version: item.version,
);

extension _DirectMedia on _DiaryState {
  List<String> mediaRecipients(Map<String, dynamic> row) => {
    for (final item in familyMedia)
      if (item.outgoing && item.record == row['id']) item.name,
  }.toList();

  Future<void> manageMedia(
    Map<String, dynamic>? row, {
    _FamilyMedia? detached,
  }) async {
    final account = owner;
    if (account == null ||
        !active ||
        busy ||
        (row == null && detached == null) ||
        row != null && (row['author'] != account || row['trashedAt'] != null)) {
      return;
    }
    final repo = ref.read(identityProvider);
    final visit = captureVisit();
    bool here() => visit() && active && owner == account;
    final video = detached?.video ?? (row?['video'] is String);
    final kind = video ? '视频' : '照片';
    busy = true;
    redrawUpdates();
    try {
      final homes = await repo.authenticatedOwner(
        account,
        (api, t) => api.localFamilies(t),
      );
      if (!here()) return;
      final boards = await Future.wait([
        for (final home in homes.items)
          _mediaForHome(
            repo,
            account,
            home.familyId,
            home.member,
            home.name,
            photoTargets: !video,
          ),
      ]);
      if (!here() || !mounted) return;
      final sent = [
        for (final board in boards)
          for (final item in board.items)
            if (item.outgoing &&
                (row == null ? item == detached : item.record == row['id']))
              item,
      ]..sort((a, b) => a.name.compareTo(b.name));
      final options = [
        if (row != null)
          for (final board in boards)
            for (final target in board.targets)
              if (canShareIn(row, target.family) &&
                  !sent.any(
                    (item) =>
                        item.family == target.family &&
                        item.target == target.device.target,
                  ))
                target,
      ];
      _Destination? selection;
      _FamilyMedia? removing;
      final tagged = row != null && !video && row['journalFamily'] != null;
      var allowDownload = false;
      final action = await showModalBottomSheet<String>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (c) {
          shareDetailsDialog = ModalRoute.of<String>(c);
          return StatefulBuilder(
            builder: (c, update) => _ShareSheet(
              icon: video ? Icons.videocam_outlined : Icons.photo_outlined,
              title: row == null ? '管理分享' : '分享$kind',
              subtitle: row == null
                  ? '停止分享后，对方已经保存到手机相册的副本会保留。'
                  : tagged
                  ? '只分享去除位置和拍摄时间的预览图。下一步逐人核对。'
                  : '只分享这份$kind和记录时间，不含日记正文。删除记录后会停止分享。',
              action: options.isEmpty
                  ? OutlinedButton(
                      onPressed: () => Navigator.pop(c),
                      child: const Text('完成'),
                    )
                  : FilledButton(
                      onPressed: selection == null
                          ? null
                          : () => Navigator.pop(c, 'send'),
                      child: Text(
                        selection == null
                            ? '确认分享'
                            : tagged
                            ? '核对分享范围'
                            : '分享给${selection!.device.name}',
                      ),
                    ),
              children: [
                for (final item in sent)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: SizedBox.square(
                      dimension: 50,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: _MediaThumbnail(
                          key: ValueKey(item),
                          item: item,
                          owner: account,
                          repo: repo,
                          active: here,
                        ),
                      ),
                    ),
                    title: Text(item.name),
                    subtitle: Text(
                      [
                        item.video
                            ? item.original
                                  ? '视频 · 可下载'
                                  : item.playable
                                  ? '视频 · 仅播放'
                                  : '视频封面'
                            : item.original
                            ? '原图'
                            : '照片预览',
                        if (item.record.isEmpty) '旧版分享',
                        if (item.time case final date?) minuteLabel(date),
                        if (homes.items.length > 1) item.home,
                      ].join(' · '),
                      style: Leaf.caption,
                    ),
                    trailing: TextButton(
                      style: TextButton.styleFrom(foregroundColor: Leaf.clay),
                      onPressed: () {
                        removing = item;
                        Navigator.pop(c, 'stop');
                      },
                      child: const Text('停止分享'),
                    ),
                  ),
                if (row == null && sent.isEmpty) const Text('这份分享已失效。'),
                if (row != null && options.isEmpty && sent.isEmpty)
                  const Text('暂无可以接收的家人，请先在「家人」确认关系和设备。'),
                if (options.isNotEmpty) ...[
                  if (sent.isNotEmpty) const Divider(),
                  const Text('选择家人', style: Leaf.caption),
                  for (final target in options)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Mark(
                        target == selection
                            ? Icons.check_rounded
                            : Icons.person_outline_rounded,
                      ),
                      title: Text(target.device.name),
                      subtitle: Text(
                        _destinationLabel(options, target),
                        style: Leaf.caption,
                      ),
                      selected: target == selection,
                      onTap: () => update(() => selection = target),
                    ),
                  if (!tagged)
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      value: allowDownload,
                      onChanged: (value) => update(() => allowDownload = value),
                      title: Text(video ? '允许下载' : '允许查看原图'),
                      subtitle: Text(
                        allowDownload
                            ? '对方可将${video ? '视频' : '原图'}存到系统相册。原件可能包含位置信息，已保存的副本无法收回。'
                            : video
                            ? '对方可以在秧秧里播放视频（含声音），不能存到系统相册。'
                            : '只分享去除位置信息的预览图。',
                      ),
                    ),
                ],
              ],
            ),
          );
        },
      );
      shareDetailsDialog = null;
      if (action == null || !here() || !mounted) return;
      String message;
      if (action == 'stop') {
        final item = removing!;
        final confirm = await showDialog<bool>(
          context: context,
          builder: (c) {
            syncDialog = ModalRoute.of<bool>(c);
            return AlertDialog(
              title: Text('停止向${item.name}分享这${item.video ? '段视频' : '张照片'}？'),
              content: const Text(
                '对方将无法在秧秧中查看。受保护照片会同时撤回对此人的逐人允许。已经保存到手机相册的副本会保留。',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(c),
                  child: const Text('取消'),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(c, true),
                  style: TextButton.styleFrom(foregroundColor: Leaf.clay),
                  child: const Text('确认停止分享'),
                ),
              ],
            );
          },
        );
        syncDialog = null;
        if (confirm != true || !here()) return;
        await repo.authenticatedOwner(
          account,
          (api, t) => api.stopMedia(_sentKey(item), t),
        );
        if (!here()) return;
        familyMedia = familyMedia
            .where((e) => e.kind != item.kind || e.asset != item.asset)
            .toList();
        message = '已停止分享';
      } else {
        final target = selection!;
        final device = target.device;
        if (!video &&
            row?['photoHash'] != null &&
            sha256.convert(utf8.encode(row!['photo'])).toString() !=
                row['photoHash']) {
          throw const FormatException('照片无法核对');
        }
        var request = RecordMediaShare(
          family: target.family,
          member: target.member,
          recipient: device.member,
          target: device.target,
          asset: const Uuid().v4(),
          record: row!['id'],
          video: video,
          access: allowDownload
              ? 'original'
              : video
              ? 'playback'
              : 'preview',
          digest: video
              ? row['video']
              : photoDigest(base64Decode(row['photo'])),
        );
        if (!video && !allowDownload) {
          var state = await repo.authenticatedOwner(
            account,
            (api, t) => api.photoPermissions(request, t),
          );
          if (!here() || !mounted) return;
          if (state.subjects.isNotEmpty) {
            while (here()) {
              if (!mounted) return;
              final choice = await showModalBottomSheet<String>(
                context: context,
                isScrollControlled: true,
                useSafeArea: true,
                builder: (c) {
                  shareDetailsDialog = ModalRoute.of<String>(c);
                  return _ShareSheet(
                    icon: Icons.shield_outlined,
                    title: '逐人核对',
                    subtitle:
                        '${_destinationLabel(options, target)} · 仅允许${device.name}在秧秧中查看这张照片的预览图。每项单独保存，全部允许后才能预览。',
                    action: FilledButton(
                      onPressed: state.subjects.every((s) => s.allowed)
                          ? () => Navigator.pop(c, 'preview')
                          : null,
                      child: const Text('预览分享内容'),
                    ),
                    children: [
                      for (final s in state.subjects)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(s.name),
                          subtitle: Text(
                            s.eligible
                                ? '成员尾号 ${s.key.substring(s.key.length - 8)}'
                                : '缺少有效监护资格，暂不能分享',
                          ),
                          trailing: TextButton(
                            key: ValueKey('permission-${s.key}'),
                            onPressed: s.eligible
                                ? () => Navigator.pop(c, s.key)
                                : null,
                            child: Text(s.allowed ? '撤回允许' : '允许查看'),
                          ),
                        ),
                    ],
                  );
                },
              );
              shareDetailsDialog = null;
              if (!here() || choice == null) return;
              if (choice == 'preview') break;
              final person = state.subjects.singleWhere((s) => s.key == choice);
              final decision = PhotoDecision(
                item: request,
                subject: choice,
                revision: state.revision,
                allow: !person.allowed,
              );
              state = await repo.authenticatedOwner(
                account,
                (api, t) => api.decidePhoto(decision, t),
              );
            }
            if (!here()) return;
            final reviewed = await repo.authenticatedOwner(
              account,
              (api, t) => api.reviewRecordPhoto(request, t),
            );
            if (!here() ||
                !mounted ||
                reviewed.count != state.subjects.length ||
                reviewed.proof.isEmpty) {
              return;
            }
            final ok = await showDialog<bool>(
              context: context,
              builder: (c) {
                syncDialog = ModalRoute.of<bool>(c);
                return AlertDialog(
                  scrollable: true,
                  title: Text('分享给${device.name}？'),
                  content: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Image.memory(base64Decode(reviewed.image), height: 180),
                      Text(
                        '${reviewed.count} 人已核对。请确认画面中没有校名或住址。仅发送上图，不含原件、位置、文件名或链接。',
                      ),
                    ],
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(c),
                      child: const Text('取消'),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.pop(c, true),
                      child: const Text('确认分享预览图'),
                    ),
                  ],
                );
              },
            );
            syncDialog = null;
            if (!here() || ok != true) return;
            request = RecordMediaShare.fromJson({
              ...request.toJson(),
              'proof': reviewed.proof,
            });
          }
        }
        final result = await repo.authenticatedOwner(
          account,
          (api, t) => api.shareRecordMedia(request, t),
        );
        if (result.asset != request.asset ||
            result.access != request.access ||
            result.sender != request.member ||
            result.recipient != request.recipient ||
            result.target != request.target) {
          throw const ApiFailure('stale_photo');
        }
        message = '已分享给${device.name}';
      }
      if (here() && mounted) {
        familyTimelineEpoch++;
        readingFamilyTimeline = false;
        unawaited(refreshFamilyTimeline());
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(message)));
      }
    } catch (error) {
      if (here() && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              error is ApiFailure && error.code == 'photo_protected'
                  ? '授权不完整或已变化，未分享。请重新核对每位孩子。'
                  : syncFailure(error, '无法核对分享状态，请联网重试。'),
            ),
          ),
        );
      }
    } finally {
      if (here()) {
        busy = false;
        shareDetailsDialog = null;
        syncDialog = null;
        redrawUpdates();
      }
    }
  }
}

String _destinationLabel(List<_Destination> options, _Destination target) {
  final device = target.device;
  final sameName = options.where(
    (e) => e.home == target.home && e.device.name == device.name,
  );
  if (sameName.length < 2) return target.home;
  return '${target.home} · ${device.device} · ${device.target.substring(0, 6)}';
}

Future<Uint8List> _readMedia(
  ApiClient api,
  String token,
  _FamilyMedia item,
  bool Function() active, {
  bool open = false,
  void Function(double)? progress,
}) async {
  if (!active() || open && item.outgoing) {
    throw const ApiFailure('unavailable');
  }
  Uint8List verify(PhotoFile file) {
    final raw = base64Decode(file.data);
    if (raw.length != file.size || photoDigest(raw) != file.digest) {
      throw const FormatException();
    }
    return raw;
  }

  if (item.outgoing) {
    return verify(await api.readSentPreview(_sentKey(item), token));
  }
  final kind = open ? item.access : 'preview';
  if (!item.video) {
    final read = PhotoRead(
      family: item.family,
      member: item.member,
      asset: item.asset,
      version: item.version,
      kind: kind,
    );
    final file = await (item.kind == 'couple'
        ? api.readCouple(read, token)
        : api.readPhotoFile(read, token));
    if (kind == 'original' &&
        (file.size != item.size || file.digest != item.digest)) {
      throw const FormatException();
    }
    return verify(file);
  }
  Future<Uint8List> part(int index) async {
    if (!active()) throw const ApiFailure('unavailable');
    final file = await api.readVideoFile(
      VideoRead(
        family: item.family,
        member: item.member,
        asset: item.asset,
        version: item.version,
        kind: kind,
        part: index,
      ),
      token,
    );
    return verify(file);
  }

  if (kind == 'preview') return part(0);
  if (item.size < 12 || item.size > clipLimit) throw const FormatException();
  final bytes = Uint8List(item.size);
  const blockSize = 131072;
  for (var offset = 0; offset < bytes.length; offset += blockSize) {
    final data = await part(offset ~/ blockSize);
    if (data.length != (item.size - offset).clamp(1, blockSize)) {
      throw const FormatException();
    }
    bytes.setRange(offset, offset + data.length, data);
    progress?.call((offset + data.length) / item.size);
  }
  if (photoDigest(bytes) != item.digest) throw const FormatException();
  return bytes;
}

class _MediaThumbnail extends StatefulWidget {
  const _MediaThumbnail({
    super.key,
    required this.item,
    required this.owner,
    required this.repo,
    required this.active,
  });
  final _FamilyMedia item;
  final String owner;
  final IdentityRepository repo;
  final bool Function() active;

  @override
  State<_MediaThumbnail> createState() => _MediaThumbnailState();
}

class _MediaThumbnailState extends State<_MediaThumbnail> {
  late final Future<String> preview = widget.repo.authenticatedOwner(
    widget.owner,
    (api, token) async => base64Encode(
      await _readMedia(
        api,
        token,
        widget.item,
        () => mounted && widget.active(),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: preview,
    builder: (context, snapshot) => Stack(
      fit: StackFit.expand,
      children: [
        const ColoredBox(color: Leaf.sky),
        if (snapshot.hasData && widget.active())
          StoryPhoto(
            key: ValueKey('shared-preview-${widget.item.asset}'),
            photo: snapshot.data,
            digest: null,
            thumbnail: true,
            active: widget.active,
          )
        else
          const Icon(Icons.photo_outlined, color: Leaf.lake),
        if (widget.item.video)
          Center(
            child: Icon(
              widget.item.playable
                  ? Icons.play_circle_fill_rounded
                  : Icons.videocam_rounded,
              color: Colors.white,
              shadows: const [Shadow(blurRadius: 5)],
            ),
          ),
      ],
    ),
  );
}

class _GrantedPreview extends StatefulWidget {
  const _GrantedPreview({
    super.key,
    required this.owner,
    required this.repo,
    required this.item,
    required this.active,
    required this.enabled,
  });
  final String owner;
  final IdentityRepository repo;
  final _FamilyMedia item;
  final bool Function() active;
  final bool enabled;

  @override
  State<_GrantedPreview> createState() => _GrantedPreviewState();
}

class _GrantedPreviewState extends State<_GrantedPreview> {
  bool opening = false;
  bool saving = false;
  bool withdrawn = false;
  double? progress;

  Future<bool> _authorized() =>
      _authorizedFor(widget.item, widget.repo, widget.owner);
  Future<bool> _authorizedFor(
    _FamilyMedia item,
    IdentityRepository repo,
    String owner,
  ) async {
    final board = await repo
        .authenticatedOwner(
          owner,
          (api, t) => api.mediaBoard(
            MediaScope(family: item.family, member: item.member),
            t,
          ),
        )
        .timeout(const Duration(seconds: 4));
    return board.here == item.target &&
        board.items.any(
          (e) =>
              e.recipient == item.member &&
              e.target == item.target &&
              e.kind == item.kind &&
              e.asset == item.asset &&
              e.version == item.version &&
              e.access == item.access,
        );
  }

  Future<void> _save(Uint8List data) async {
    if (!mounted || !widget.active() || !widget.item.original || saving) return;
    final messenger = ScaffoldMessenger.of(context);
    final revision = IdentityRepository.sessionRevision.value;
    final item = widget.item;
    final repo = widget.repo;
    final account = widget.owner;
    bool current() => revision == IdentityRepository.sessionRevision.value;
    void notify(String text) {
      if (current() && messenger.mounted) {
        messenger.showSnackBar(SnackBar(content: Text(text)));
      }
    }

    saving = true;
    try {
      // The permission dialog may suspend the viewer. Revalidate the exact
      // recipient, device, version and access level before writing a copy.
      if (await clipChannel.invokeMethod<bool>('allowAlbumAdd') != true) {
        notify('未获得添加照片的权限，可在系统设置中开启。');
        return;
      }
      if (!current()) return;
      if (!await _authorizedFor(item, repo, account)) {
        notify('分享已停止，无法保存。');
        return;
      }
      if (!current()) return;
      final saved = await clipChannel.invokeMethod<bool>('addGrantedOriginal', {
        'bytes': data,
        'video': item.video,
      });
      notify(saved == true ? '已存到系统相册，停止分享后仍会保留。' : '保存未完成，请检查相册权限和可用空间。');
    } catch (_) {
      notify('未能保存，请检查网络或分享权限。');
    } finally {
      saving = false;
    }
  }

  Future<void> _open() async {
    if (!widget.active() || opening || withdrawn) return;
    final item = widget.item;
    setState(() => opening = true);
    var live = true;
    bool valid() => live && mounted && widget.active();
    Timer? watch;
    PageRoute<void>? photo;
    var playing = false;
    void close() {
      if (!live) return;
      live = false;
      watch?.cancel();
      if (playing) closeSharedClip();
      final route = photo;
      if (route != null && route.isActive) route.navigator?.removeRoute(route);
    }

    void withdraw() {
      if (valid()) setState(() => withdrawn = true);
      close();
    }

    final lifecycle = AppLifecycleListener(onInactive: close);
    IdentityRepository.sessionRevision.addListener(close);
    try {
      final data = await widget.repo.authenticatedOwner(
        widget.owner,
        (api, t) => _readMedia(
          api,
          t,
          item,
          valid,
          open: true,
          progress: (value) {
            if (valid()) setState(() => progress = value);
          },
        ),
      );
      if (!valid()) return;
      if (!await _authorized()) return withdraw();
      if (!valid() || !mounted) return;
      var checking = false;
      watch = Timer.periodic(const Duration(seconds: 2), (_) async {
        if (!valid()) return close();
        if (checking) return;
        checking = true;
        try {
          if (!await _authorized()) withdraw();
        } catch (_) {
          // A shared item has no offline lease in the account diary.
          close();
        } finally {
          checking = false;
        }
      });
      if (item.playable) {
        playing = true;
        await showSharedClip(
          context,
          data,
          active: valid,
          saveToAlbum: item.original
              ? () {
                  if (valid()) unawaited(_save(data));
                }
              : null,
        );
        playing = false;
      } else {
        final image = await decodePhoto(data, preview: !item.original);
        try {
          if (!valid() || !mounted) return;
          final route = photo = MaterialPageRoute<void>(
            fullscreenDialog: true,
            builder: (c) => Scaffold(
              backgroundColor: Colors.black,
              appBar: AppBar(
                backgroundColor: Colors.black,
                foregroundColor: Colors.white,
                actions: [
                  if (item.original)
                    IconButton(
                      tooltip: '存到相册',
                      icon: const Icon(Icons.download_rounded),
                      onPressed: () {
                        if (valid()) unawaited(_save(data));
                      },
                    ),
                ],
                title: Text('${item.name}分享的${item.video ? '视频封面' : '照片'}'),
              ),
              body: SafeArea(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    InteractiveViewer(
                      maxScale: 12,
                      child: RawImage(image: image, fit: BoxFit.contain),
                    ),
                    if (item.video)
                      const Align(
                        alignment: Alignment.bottomCenter,
                        child: Padding(
                          padding: EdgeInsets.all(20),
                          child: Text(
                            '对方只分享了封面',
                            style: TextStyle(color: Colors.white),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          );
          await Navigator.of(context, rootNavigator: true).push(route);
          await route.completed;
        } finally {
          image.dispose();
        }
      }
    } catch (error) {
      if (valid() && mounted) {
        if (error is ApiFailure &&
            {'unavailable', 'stale_photo'}.contains(error.code)) {
          withdraw();
        }
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('暂时无法打开，分享可能已停止。')));
      }
    } finally {
      live = false;
      watch?.cancel();
      lifecycle.dispose();
      IdentityRepository.sessionRevision.removeListener(close);
      if (mounted) {
        setState(() {
          opening = false;
          progress = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (withdrawn) return const SizedBox.shrink();
    final item = widget.item;
    final kind = item.video
        ? item.playable
              ? '视频'
              : '视频封面'
        : '照片';
    return Semantics(
      button: true,
      label: '${item.name}分享的$kind',
      child: InkWell(
        onTap: widget.enabled && !opening ? _open : null,
        child: Column(
          children: [
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _MediaThumbnail(
                      item: item,
                      owner: widget.owner,
                      repo: widget.repo,
                      active: widget.active,
                    ),
                    if (opening)
                      Center(child: CircularProgressIndicator(value: progress)),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              item.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Leaf.caption,
            ),
          ],
        ),
      ),
    );
  }
}

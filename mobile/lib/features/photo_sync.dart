part of 'diary.dart';

Future<Uint8List> videoCover(Uri url) async {
  final data = await clipChannel
      .invokeMethod<Uint8List>('videoCover', url.toString())
      .timeout(const Duration(seconds: 15));
  if (data == null || data.isEmpty || data.length > 262144) {
    throw const FormatException();
  }
  return data;
}

String photoDigest(Uint8List bytes) => sha256.convert(bytes).toString();

Future<Uint8List> syncPreview(Uint8List raw) async {
  final image = await decodePhoto(raw, preview: true);
  try {
    final data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
    final bytes = data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
    if (photoDigest(bytes) == photoDigest(raw)) {
      // Re-render identical tiny PNGs with a transparent border.
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder).drawImage(image, ui.Offset.zero, ui.Paint());
      final pic = recorder.endRecording();
      final padded = await pic.toImage(image.width + 1, image.height + 1);
      pic.dispose();
      try {
        return (await padded.toByteData(format: ui.ImageByteFormat.png))!.buffer
            .asUint8List();
      } finally {
        padded.dispose();
      }
    }
    return bytes;
  } finally {
    image.dispose();
  }
}

Future<void> verifyPhotoFile(
  PhotoFile file,
  PhotoInfo info,
  bool original,
) async {
  final bytes = base64Decode(file.data);
  if (bytes.length != file.size ||
      photoDigest(bytes) != file.digest ||
      original &&
          (info.access != 'original' ||
              info.size != file.size ||
              info.digest != file.digest)) {
    throw const FormatException();
  }
  (await decodePhoto(bytes, preview: !original)).dispose();
}

bool eligiblePhoto(Map<String, dynamic> r, String owner, String? family) =>
    r['kind'] == '时光日记' &&
    r['author'] == owner &&
    r['trashedAt'] == null &&
    (family == null || canShareIn(r, family)) &&
    r['photo'] is String &&
    (recordDay(r)?.isBefore(DateUtils.dateOnly(DateTime.now())) ?? false);

class _Photos extends StatefulWidget {
  final bool video;
  final String owner;
  const _Photos(
    this.video,
    this.owner,
    this.repo,
    this.home,
    this.row,
    this.active,
    this.history,
  );
  final List<Map<String, dynamic>>? history;
  final IdentityRepository repo;
  final LocalFamily? home;
  final Map<String, dynamic>? row;
  final bool Function() active;
  @override
  State<_Photos> createState() => _PhotosState();
}

class _PhotosState extends State<_Photos> with WidgetsBindingObserver {
  bool get video => widget.video;
  Timer? expiry, refresh;
  bool foreground = true;
  int epoch = 0;
  int ticket = 0;
  bool get valid => active && foreground && ticket == epoch;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    if (!foreground) {
      epoch++;
      lock();
    } else if (active && !busy) {
      run();
    }
  }

  void expire(Duration remaining) {
    expiry?.cancel();
    expiry = Timer(remaining, () {
      if (!active) return;
      epoch++;
      lock();
      if (!busy && foreground) run();
    });
  }

  PhotoBoard? board;
  PhotoScope? scope;
  String? cacheKey;
  String message = '';
  bool busy = false;
  final files = <String, PhotoFile>{};
  final originals = <String>{};
  bool get active => mounted && widget.active();
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    refresh = Timer.periodic(const Duration(seconds: 30), (_) {
      if (active &&
          foreground &&
          !busy &&
          !reviewing &&
          board != null &&
          ModalRoute.of(context)?.isCurrent == true) {
        run();
      }
    });
    IdentityRepository.sessionRevision.addListener(lock);
    run();
  }

  DialogRoute<bool>? reviewDialog;
  void lock() {
    final route = reviewDialog;
    if (route != null && route.isActive) route.navigator?.removeRoute(route);
    epoch++;
    if (mounted) {
      setState(() {
        files.clear();
        board = null;
      });
    }
  }

  @override
  void dispose() {
    IdentityRepository.sessionRevision.removeListener(lock);
    WidgetsBinding.instance.removeObserver(this);
    refresh?.cancel();
    expiry?.cancel();
    super.dispose();
  }

  Future<void> purge({bool reset = true}) async {
    if (video && reset && cacheKey != null) await pruneVideos(cacheKey!, {});
    files.clear();
    originals.clear();
    board = null;
    if (cacheKey != null) await vault.delete(key: cacheKey!);
  }

  Future<void> save() async {
    if (!valid) return;
    expire(const Duration(hours: 24));
    await vault.write(
      key: cacheKey!,
      value: jsonEncode({
        'board': board!.toJson(),
        'originals': originals.toList(),
        'time': DateTime.now().toUtc().toIso8601String(),
        'files': files.map((k, v) => MapEntry(k, v.toJson())),
      }),
    );
  }

  Future<void> offline() async {
    final text = await vault.read(key: cacheKey!);
    if (text == null) return;
    final data = jsonDecode(text);
    final age = DateTime.now().toUtc().difference(DateTime.parse(data['time']));
    if (age.isNegative || age >= const Duration(hours: 24)) {
      await purge();
      message = '离线授权已到期，请联网核对';
      return;
    }
    expire(const Duration(hours: 24) - age);
    final last = PhotoBoard.fromJson(data['board']);
    for (final item in last.items.where(
      (i) => i.target == last.here && i.recipient == scope!.member,
    )) {
      if (video &&
          item.access == 'original' &&
          data['originals'].contains(item.asset)) {
        originals.add(item.asset);
      }
      final json = data['files'][item.asset];
      if (json == null) continue;
      final file = PhotoFile.fromJson(json);
      final original = !video && data['originals'].contains(item.asset);
      await verifyPhotoFile(file, item, original);
      files[item.asset] = file;
      if (original) originals.add(item.asset);
    }
    board = last;
    message = '离线 · 按上次核验（${data['time']}）回看，权限可能变化，最长24小时';
  }

  bool online = false;
  Future<void> run({
    PhotoChange? change,
    PhotoInfo? read,
    bool original = false,
    bool clear = false,
  }) async {
    if (busy || !active || !foreground) return;
    ticket = epoch;
    setState(() {
      busy = true;
      message = '正在核对授权';
      online = false;
    });
    bool checked = false;
    try {
      await widget.repo.authenticated((api, token) async {
        final prefix =
            IdentityRepository.photoPrefix(token) + (video ? '.video' : '');
        final home = widget.home;
        if (home != null) {
          scope = PhotoScope(family: home.familyId, member: home.member);
        } else {
          final saved = await vault.read(key: prefix);
          if (saved == null) {
            message = '还没有可离线查看的内容，请联网选择家庭。';
            return;
          }
          scope = PhotoScope.fromJson(jsonDecode(saved));
        }
        final s = scope!;
        cacheKey = '$prefix.${s.family}.${s.member}';
        if (clear) {
          await purge();
          message = '已清除本机同步副本';
          return;
        }
        if (!valid) return;
        final fresh = await (video
            ? api.videoBoard(s, token)
            : api.photoBoard(s, token));
        checked = true;
        if (!valid) return;
        final old = await vault.read(key: cacheKey!);
        await purge(reset: false);
        board = fresh;
        if (!valid) return;
        await vault.write(key: prefix, value: jsonEncode(s.toJson()));
        if (old != null) {
          try {
            final data = jsonDecode(old);
            final previous = PhotoBoard.fromJson(data['board']);
            for (final i in fresh.items.where(
              (i) => i.target == fresh.here && i.recipient == s.member,
            )) {
              if (!previous.items.any(
                (p) => p.asset == i.asset && p.version == i.version,
              )) {
                continue;
              }
              if (video &&
                  i.access == 'original' &&
                  data['originals'].contains(i.asset)) {
                originals.add(i.asset);
              }
              final json = data['files'][i.asset];
              if (json == null) continue;
              final file = PhotoFile.fromJson(json);
              final full = !video && data['originals'].contains(i.asset);
              await verifyPhotoFile(file, i, full);
              files[i.asset] = file;
              if (full) originals.add(i.asset);
            }
          } catch (_) {
            message = '本机副本损坏，请重新下载';
          }
        }
        if (video) await pruneVideos(cacheKey!, originals);
        await save();
        if (!valid) return;
        if (change != null) {
          if (video) {
            if (change.version == 0) {
              if (change.access == 'preview') {
                late Uint8List bytes;
                await readClip(widget.owner, widget.row!['id'], () => valid, (
                  url,
                ) async {
                  bytes = await videoCover(url);
                });
                if (!valid) return;
                await uploadVideo(
                  token,
                  {...change.toJson(), 'digest': photoDigest(bytes)},
                  null,
                  cover: bytes,
                );
              } else {
                await readClip(
                  widget.owner,
                  widget.row!['id'],
                  () => valid,
                  (url) => uploadVideo(token, change.toJson(), url),
                );
              }
            } else {
              await uploadVideo(token, change.toJson(), null);
            }
          } else {
            if (widget.history != null && change.version == 0) {
              if (!fresh.devices.any(
                (d) =>
                    d.target == change.target && d.member == change.recipient,
              )) {
                throw const ApiFailure('stale_photo');
              }
              await checkHistory();
              final receipt =
                  fresh.items
                      .where((i) => i.asset == change.asset)
                      .firstOrNull ??
                  await api.changePhoto(change, token);
              if (receipt.version != 1 ||
                  receipt.sender != s.member ||
                  receipt.recipient != change.recipient ||
                  receipt.target != change.target ||
                  receipt.access != change.access ||
                  receipt.digest != change.digest) {
                throw const ApiFailure('stale_photo');
              }
              delivered.add(change.asset);
            } else {
              await api.changePhoto(change, token);
            }
          }
          board = await (video
              ? api.videoBoard(s, token)
              : api.photoBoard(s, token));
          await purgeChanged();
          await save();
        }
        if (read != null) {
          if (!fresh.items.any(
            (i) =>
                i.asset == read.asset &&
                i.version == read.version &&
                i.target == fresh.here &&
                (!original || i.access == 'original'),
          )) {
            throw const ApiFailure('stale_photo');
          }
          if (video) {
            Future<Uint8List> part(int n) async {
              final f = await api.readVideoFile(
                VideoRead(
                  family: s.family,
                  member: s.member,
                  asset: read.asset,
                  version: read.version,
                  kind: original ? 'original' : 'preview',
                  part: n,
                ),
                token,
              );
              final bytes = base64Decode(f.data);
              if (photoDigest(bytes) != f.digest || bytes.length != f.size) {
                throw const FormatException();
              }
              if (!original) {
                await verifyPhotoFile(f, read, false);
                files[read.asset] = f;
              }
              return bytes;
            }

            if (original) {
              await receiveVideo(
                cacheKey!,
                read.asset,
                read.size,
                read.digest,
                () => valid,
                part,
                () async {
                  final latest = await api.videoBoard(s, token);
                  if (!latest.items.any(
                    (i) =>
                        i.asset == read.asset &&
                        i.version == read.version &&
                        i.access == 'original' &&
                        i.target == latest.here &&
                        i.recipient == s.member,
                  )) {
                    throw const ApiFailure('stale_photo');
                  }
                },
                (url) => probe(url, true),
              );
              files.remove(read.asset);
              originals.add(read.asset);
            } else {
              await part(0);
            }
          } else {
            final file = await api.readPhotoFile(
              PhotoRead(
                family: s.family,
                member: s.member,
                asset: read.asset,
                version: read.version,
                kind: original ? 'original' : 'preview',
              ),
              token,
            );
            await verifyPhotoFile(file, read, original);
            if (!valid) return;
            files[read.asset] = file;
            if (original) originals.add(read.asset);
          }
          await save();
        }
        online = true;
        if (message == '正在核对授权') {
          message = '已核对 · 本机设备 ${fresh.here.substring(0, 8)}';
        }
      });
    } on ApiFailure catch (e) {
      if (!valid) return;
      if (e.code == 'network') {
        message = '网络中断，请重试';
        if (!checked && cacheKey != null) {
          files.clear();
          originals.clear();
          board = null;
          try {
            await offline();
          } catch (_) {
            await purge();
            message = '副本损坏，请联网重试';
          }
        }
      } else {
        await purge();
        message = '设备、身份或授权失效，请重新核对';
      }
    } catch (error) {
      files.clear();
      originals.clear();
      message = error is PlatformException && error.code == 'cover_size'
          ? '此设备仅支持尺寸已知且不超过 1080p 的视频封面，未发送。'
          : video && change?.access == 'preview' && change?.version == 0
          ? '封面提取或发送失败，请重试。未发送原片。'
          : '校验或保存失败，请重试';
    } finally {
      if (active) {
        setState(() {
          busy = false;
        });
        if (!valid) {
          lock();
          if (foreground) unawaited(run());
        }
      }
    }
  }

  Future<void> purgeChanged() async {
    files.removeWhere(
      (id, _) => !board!.items.any(
        (i) =>
            i.asset == id &&
            (!originals.contains(id) || i.access == 'original'),
      ),
    );
    if (video) {
      originals.removeWhere(
        (id) =>
            !board!.items.any((i) => i.asset == id && i.access == 'original'),
      );
      await pruneVideos(cacheKey!, originals);
    } else {
      originals.removeWhere((id) => !files.containsKey(id));
    }
  }

  Future<void> probe(Uri url, bool test) =>
      _videoViewer(context, url, () => valid, test, () async => valid);
  Future<void> play(PhotoInfo item) async {
    setState(() => busy = true);
    // The normal refresh pauses while the player owns the current route.
    var watching = true;
    var denied = false;
    var checking = false;
    Future<bool> authorized() async {
      if (!valid || !watching) return false;
      try {
        final latest = await widget.repo.authenticated(
          (a, t) => a.videoBoard(scope!, t),
        );
        if (latest.items.any(
          (i) =>
              i.asset == item.asset &&
              i.version == item.version &&
              i.access == 'original' &&
              i.target == latest.here &&
              i.recipient == scope!.member,
        )) {
          return valid && watching;
        }
      } on ApiFailure catch (e) {
        // Existing offline leases are bounded by expiry, never extended here.
        if (e.code == 'network') return valid && watching;
      } catch (_) {
        // An unreadable response cannot prove access.
      }
      if (watching && valid) {
        denied = true;
        lock();
      }
      return false;
    }

    final watch = Timer.periodic(const Duration(seconds: 3), (_) async {
      if (checking || !valid) return;
      checking = true;
      try {
        await authorized();
      } finally {
        checking = false;
      }
    });
    try {
      await playSynced(
        cacheKey!,
        item.asset,
        item.size,
        item.digest,
        () => valid,
        (url) => _videoViewer(context, url, () => valid, false, authorized),
      );
    } catch (_) {
      originals.remove(item.asset);
      message = '无法播放，请联网重新下载';
    } finally {
      watching = false;
      watch.cancel();
      if (denied) {
        originals.remove(item.asset);
        final key = cacheKey!;
        try {
          final saved = await vault.read(key: key);
          if (saved != null && active) {
            final data = jsonDecode(saved);
            data['originals'].remove(item.asset);
            data['files'].remove(item.asset);
            data['board']['items'].removeWhere((i) => i['asset'] == item.asset);
            await vault.write(key: key, value: jsonEncode(data));
          }
          await pruneVideos(key, originals);
        } catch (_) {
          await vault.delete(key: key);
        }
      }
      if (mounted) {
        setState(() => busy = false);
        if (!valid && foreground) unawaited(run());
      }
    }
  }

  int reviewEpoch = -1;
  bool reviewing = false;
  final delivered = <String>{};
  Future<void> checkHistory() async {
    if (epoch != reviewEpoch) throw const FormatException();
    final rows = await diaryRows(widget.owner);
    for (final old in widget.history!) {
      final current = rows.singleWhere((r) => r['id'] == old['id']);
      if (!eligiblePhoto(current, widget.owner, scope!.family) ||
          jsonEncode(current) != jsonEncode(old)) {
        throw const FormatException();
      }
      final data = current['photo'] as String;
      if (current['photoHash'] != null &&
          sha256.convert(utf8.encode(data)).toString() !=
              current['photoHash']) {
        throw const FormatException();
      }
    }
    if (!valid ||
        await widget.repo.diaryOwner() != widget.owner ||
        epoch != reviewEpoch ||
        !valid) {
      throw const FormatException();
    }
  }

  Future<void> shareHistory(PhotoTarget device, bool full) async {
    if (reviewing || busy || !valid) return;
    reviewEpoch = epoch;
    setState(() => reviewing = true);
    final rows = widget.history!;
    try {
      for (final (index, row) in rows.indexed) {
        await checkHistory();
        final raw = base64Decode(row['photo']);
        (await decodePhoto(raw, preview: true)).dispose();
        if (!valid || !mounted || reviewEpoch != epoch) return;
        final route = DialogRoute<bool>(
          context: context,
          builder: (c) => AlertDialog(
            title: Text('核对合影 ${index + 1}/${rows.length}'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  StoryPhoto(
                    photo: row['photo'],
                    digest: row['photoHash'],
                    active: () => valid && epoch == reviewEpoch,
                  ),
                  Text(
                    '${widget.home!.name} · ${device.name} · ${device.member.substring(0, 8)} · ${device.device} ${device.target.substring(0, 8)}\n${full ? "允许原图，可能含位置" : "仅发预览"}。不含正文或其他附件。删除记录不会撤回已发照片，另存副本无法收回。',
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c, false),
                child: const Text('取消'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(c, true),
                child: Text(index + 1 == rows.length ? '确认发送' : '下一张'),
              ),
            ],
          ),
        );
        reviewDialog = route;
        final ok = await Navigator.of(context, rootNavigator: true).push(route);
        reviewDialog = null;
        if (ok != true || !valid || reviewEpoch != epoch) return;
      }
      for (final row in rows) {
        await checkHistory();
        final raw = base64Decode(row['photo']);
        final bytes = full ? raw : await syncPreview(raw);
        final digest = photoDigest(bytes);
        final key =
            '${row["id"]}.$digest.${device.member}.${device.target}.$full';
        final asset = operations.putIfAbsent(key, () => const Uuid().v4());
        if (delivered.contains(asset)) {
          if (board?.items.any(
                (i) => i.asset == asset && i.version == 1 && i.digest == digest,
              ) !=
              true) {
            throw const FormatException();
          }
          continue;
        }
        if (!valid) return;
        await run(
          change: PhotoChange(
            family: scope!.family,
            member: scope!.member,
            target: device.target,
            recipient: device.member,
            asset: asset,
            version: 0,
            access: full ? 'original' : 'preview',
            data: base64Encode(bytes),
            digest: digest,
          ),
        );
        if (!valid || !delivered.contains(asset)) {
          message = '发送未完成，请联网核对后按原权限重试';
          return;
        }
      }
      message = '已核对 ${rows.length} 张合影的发送回执';
    } catch (_) {
      message = '记录或身份已变化，请返回重新选择并预览';
    } finally {
      if (mounted) setState(() => reviewing = false);
    }
  }

  final operations = <String, String>{};
  Future<void> send(PhotoTarget device, bool full) async {
    if (widget.history != null) return shareHistory(device, full);
    final row = widget.row!;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(
          serverRecordsEnabled
              ? (video ? '确认分享视频' : '确认分享照片')
              : (video ? '确认同步视频' : '确认同步照片'),
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (video)
                Text(
                  '${widget.home!.name} · ${device.name} · ${device.member.substring(0, 8)} · ${device.device} ${device.target.substring(0, 8)}\n${full ? "发送完整视频，可能含位置和声音。服务端提取封面，降为预览后仍保留封面。" : "只发送静态封面，不含声音和定位，不能恢复原片。"}删除记录不会撤回授权，已另存文件无法收回。',
                )
              else ...[
                StoryPhoto(
                  photo: row['photo'],
                  digest: row['photoHash'],
                  active: widget.active,
                ),
                Text(
                  '${widget.home!.name} · ${device.name} · ${device.member.substring(0, 8)} · ${device.device} ${device.target.substring(0, 8)}\n附件 1 张，不含正文。删除记录不会撤回这份授权。\n${full ? "允许下载原图，可能含位置等信息。撤回不能收回已另存文件。" : "仅分享去除元数据的缩略图，不含原图。"}',
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('确认发送'),
          ),
        ],
      ),
    );
    if (ok != true || !active) return;
    try {
      if (video) {
        await run(
          change: PhotoChange(
            family: scope!.family,
            member: scope!.member,
            target: device.target,
            recipient: device.member,
            asset: operations.putIfAbsent(
              '${device.target}.$full',
              () => const Uuid().v4(),
            ),
            version: 0,
            access: full ? 'original' : 'preview',
            data: '',
            digest: row['video'],
          ),
        );
        return;
      }
      final data = row['photo'] as String;
      if (row['photoHash'] != null &&
          sha256.convert(utf8.encode(data)).toString() != row['photoHash']) {
        throw const FormatException();
      }
      final raw = base64Decode(data);
      final bytes = full ? raw : await syncPreview(raw);
      final key = '${device.target}.$full';
      await run(
        change: PhotoChange(
          family: scope!.family,
          member: scope!.member,
          target: device.target,
          recipient: device.member,
          asset: operations.putIfAbsent(key, () => const Uuid().v4()),
          version: 0,
          access: full ? 'original' : 'preview',
          data: base64Encode(bytes),
          digest: photoDigest(bytes),
        ),
      );
    } catch (_) {
      if (active) setState(() => message = '照片损坏，未发送');
    }
  }

  void restrict(PhotoInfo i, String access) => run(
    change: PhotoChange(
      family: scope!.family,
      member: scope!.member,
      target: i.target,
      recipient: i.recipient,
      asset: i.asset,
      version: i.version,
      access: access,
      data: '',
      digest: i.digest,
    ),
  );
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(
        serverRecordsEnabled
            ? video
                  ? '共享视频'
                  : '共享照片'
            : video
            ? '同步视频'
            : '同步照片',
      ),
    ),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (widget.active() && foreground) ...[
            Text(message),
            if (!serverRecordsEnabled)
              Text(
                video ? '同步和封面均不算备份。默认仅本机。仅预览时换机缺少视频原件。' : '预览不算异机备份。默认仅本机。',
              ),
            if (!busy && !reviewing) ...[
              TextButton(
                onPressed: () => run(),
                child: const Text(serverRecordsEnabled ? '重新加载' : '联网核对 / 重试'),
              ),
              if (!serverRecordsEnabled)
                TextButton(
                  onPressed: () => run(clear: true),
                  child: const Text('清除本机同步副本'),
                ),
              if (board != null) ...[
                Text(
                  serverRecordsEnabled
                      ? widget.home!.name
                      : '家庭 ${scope!.family.substring(0, 8)}',
                ),
                if (widget.row != null && online)
                  for (final d in board!.devices.where(
                    (d) => d.target != board!.here,
                  )) ...[
                    Text(
                      '${d.name} · ${d.member.substring(0, 8)} · ${d.device} ${d.target.substring(0, 8)}',
                    ),
                    Wrap(
                      children: [
                        TextButton(
                          onPressed: () => send(d, false),
                          child: const Text('仅发预览'),
                        ),
                        TextButton(
                          onPressed: () => send(d, true),
                          child: Text(video ? '允许原片' : '允许原图'),
                        ),
                      ],
                    ),
                  ],
                for (final i in board!.items) ...[
                  const Divider(),
                  Text(
                    '${i.sender.substring(0, 8)} → ${i.recipient.substring(0, 8)} · ${i.asset.substring(0, 8)} → ${i.target.substring(0, 8)} · ${i.access == "original" ? (video ? "允许原片" : "允许原图") : "仅预览"}',
                  ),
                  if (i.sender == scope!.member && online)
                    Wrap(
                      children: [
                        if (i.access == 'original')
                          TextButton(
                            onPressed: () => restrict(i, 'preview'),
                            child: const Text('降为预览'),
                          ),
                        TextButton(
                          onPressed: () => restrict(i, 'revoked'),
                          child: Text(video ? '撤回视频' : '撤回照片'),
                        ),
                      ],
                    ),
                  if (i.target == board!.here &&
                      i.recipient == scope!.member) ...[
                    if (video && originals.contains(i.asset))
                      TextButton(
                        onPressed: () => play(i),
                        child: const Text(
                          serverRecordsEnabled ? '播放原片' : '播放同步原片',
                        ),
                      )
                    else if (files.containsKey(i.asset)) ...[
                      StoryPhoto(
                        key: ObjectKey(files[i.asset]),
                        photo: files[i.asset]!.data,
                        digest: null,
                        active: widget.active,
                        original: originals.contains(i.asset),
                      ),
                      Text(originals.contains(i.asset) ? '原图已同步' : '仅缓存预览'),
                    ],
                    if ((online || video) && !originals.contains(i.asset))
                      Wrap(
                        children: [
                          TextButton(
                            onPressed: () => run(read: i),
                            child: const Text('查看预览'),
                          ),
                          if (i.access == 'original')
                            TextButton(
                              onPressed: () => run(read: i, original: true),
                              child: Text(video ? '下载原片 / 重试' : '下载原图'),
                            ),
                        ],
                      ),
                  ],
                ],
              ],
            ],
          ] else
            const Text('身份已变化，请返回'),
        ],
      ),
    ),
  );
}

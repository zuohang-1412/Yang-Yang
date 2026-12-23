part of 'reminders.dart';

class _NasPage extends StatefulWidget {
  const _NasPage(this.parent, this.board);
  final _QuotaPageState parent;
  final LifeBoard board;
  @override
  State<_NasPage> createState() => _NasState();
}

class _NasState extends State<_NasPage> {
  _MovePlan? plan;
  bool cleaning = false;
  void changeMove(String text, bool running) => setState(() {
    busy = running;
    status = text;
  });
  final address = TextEditingController(),
      user = TextEditingController(),
      secret = TextEditingController();
  late final parent = widget.parent;
  late final owner = parent.quota!.owner;
  bool get active => mounted && parent.active && widget.board == parent.board;
  bool busy = false;
  String status = '';
  final entries =
      <({Map<String, dynamic> row, String kind, Uint8List preview})>[];
  @override
  void initState() {
    super.initState();
    IdentityRepository.sessionRevision.addListener(clear);
    load();
    timer = Timer.periodic(const Duration(seconds: 5), (_) => audit());
  }

  @override
  void dispose() {
    timer.cancel();
    expiry?.cancel();
    targets.clear();
    retained.clear();
    IdentityRepository.sessionRevision.removeListener(clear);
    address.dispose();
    user.dispose();
    secret.dispose();
    super.dispose();
  }

  late final Timer timer;
  bool locked = false, checking = false;
  void clear() {
    if (!mounted || locked) return;
    locked = true;
    plan = null;
    resetReport();
    inventory.clear();
    targets.clear();
    retained.clear();
    entries.clear();
    address.clear();
    user.clear();
    secret.clear();
    setState(() => status = '权限已变更或无法核对，请返回重试');
  }

  Future<bool> trusted() async {
    final result = await parent.widget.repo.authenticated(
      (a, t) => a.personalArchive(t),
    );
    return active && result.owner == owner && result.trusted;
  }

  Future<void> audit() async {
    if (checking || locked || !active) return;
    checking = true;
    try {
      if (!await trusted()) return clear();
      for (final e in inventory.toList()) {
        if (!await permitted(e.kind) || !await nasEligible(owner, e.row)) {
          return clear();
        }
      }
    } catch (_) {
      clear();
    } finally {
      checking = false;
    }
  }

  Future<bool> permitted(String kind) async =>
      active &&
      !locked &&
      await parent.widget.repo.diaryOwner() == owner &&
      await vault.read(key: parent.key('个人')) == '1' &&
      await vault.read(key: parent.key(kind)) == '自有设备' &&
      active;

  Uint8List photo(Map<String, dynamic> row) {
    final raw = row['photo'] as String;
    if (row['photoHash'] != null &&
        sha256.convert(utf8.encode(raw)).toString() != row['photoHash']) {
      throw const FormatException();
    }
    return base64Decode(raw);
  }

  final retained = <Uint8List>[];
  final targets = <String, NasStore>{};
  final inventory =
      <({Map<String, dynamic> row, String kind, String? hash, int? size})>[];
  String report = '';
  Timer? expiry;
  void resetReport() {
    expiry?.cancel();
    plan = null;
    report = '';
  }

  void addTarget() {
    setState(() {
      try {
        final store = NasStore(
          Uri.parse(address.text.trim()),
          user.text,
          secret.text,
        );
        targets[store.directory] = store;
        resetReport();
        address.clear();
        user.clear();
        secret.clear();
        status = '已选 ${targets.length} 个目录';
      } catch (_) {
        status = '请检查目录和凭据';
      }
    });
  }

  Future<void> inventoryRow(Map<String, dynamic> row, String kind) async {
    final video = kind == '视频';
    final key =
        'nas134.${sha256.convert(utf8.encode(jsonEncode([owner, row["id"], row["version"], kind])))}';
    final saved = await vault.read(key: key);
    if (saved == null &&
        !row.containsKey(video ? 'video' : 'photo') &&
        !row.containsKey(video ? 'videoBytes' : 'photoHash')) {
      return;
    }
    String? hash;
    int? size;
    try {
      final original = await originalFor(owner, row, kind);
      if (original != null && original.cleaned) {
        hash = original.ref.hash;
        size = original.ref.size;
      } else if (saved != null) {
        final parts = saved.split(':');
        hash = parts.first;
        size = int.parse(parts.last);
      } else if (video) {
        hash = row['video'];
        size = row['videoBytes'];
      } else {
        final bytes = photo(row);
        final image = await decodePhoto(bytes, preview: true);
        image.dispose();
        hash = sha256.convert(bytes).toString();
        size = bytes.length;
      }
      if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(hash!) || size! <= 0) {
        throw const FormatException();
      }
      if (saved == null &&
          await permitted(kind) &&
          await nasEligible(owner, row)) {
        await vault.write(key: key, value: '$hash:$size');
      }
    } catch (_) {
      hash = null;
      size = null;
    }
    if (active && !locked) {
      inventory.add((row: row, kind: kind, hash: hash, size: size));
    }
  }

  Future<void> inspectAll() async {
    setState(() {
      busy = true;
      status = '正在核对原件';
      resetReport();
    });
    final items = inventory.toList();
    final devices = targets.values.toList();
    final elapsed = Stopwatch()..start();
    Future<bool> current() async {
      if (locked || !active || !await trusted()) return false;
      for (final e in items) {
        if (!await permitted(e.kind) || !await nasEligible(owner, e.row)) {
          return false;
        }
      }
      return active && !locked;
    }

    try {
      if (!await current()) return clear();
      final lines = <String>[];
      final good = List.generate(items.length, (_) => <String>[]);
      for (int d = -1; d < devices.length; d++) {
        final name = d < 0 ? '本机' : '目录 ${d + 1}';
        final details = <String>[];
        final seen = <String, String>{};
        final verified = <String>{};
        int count = 0, total = 0;
        for (final (i, e) in items.indexed) {
          final (:row, :kind, :hash, :size) = e;
          String result = '未知';
          if (hash != null && size != null) {
            if (d < 0) {
              try {
                if (kind == '视频') {
                  if (row['video'] == null) {
                    result = '缺件';
                  } else {
                    await backupClip(owner, row, (_) async {});
                    result = row['video'] == hash && row['videoBytes'] == size
                        ? '一致'
                        : '损坏';
                  }
                } else if (row['photo'] == null) {
                  result = '缺件';
                } else {
                  final b = photo(row);
                  result =
                      b.length == size && sha256.convert(b).toString() == hash
                      ? '一致'
                      : '损坏';
                }
              } on MissingClipPart {
                result = '缺件';
              } on FormatException {
                result = '损坏';
              }
            } else {
              final ref = (await originalFor(owner, row, kind))?.ref;
              final moved =
                  ref != null &&
                  NasStore(Uri.parse(ref.folder), 'x', 'x').directory ==
                      devices[d].directory;
              final id = '$kind:$hash:$size:$moved';
              if (moved) {
                result = seen[id] ??= await devices[d].inspectMoved(
                  owner,
                  ref,
                  () => current(),
                );
              } else {
                result = seen[id] ??= await devices[d].inspect(
                  owner,
                  kind,
                  hash,
                  size,
                  () async =>
                      active &&
                      !locked &&
                      await permitted(kind) &&
                      await trusted() &&
                      await nasEligible(owner, row) &&
                      active &&
                      !locked,
                );
              }
            }
            if (result == '一致') {
              good[i].add(name);
              count++;
              if (verified.add(d < 0 ? '$i' : '$kind:$hash')) {
                total += size;
              }
            }
          }
          details.add('$kind #${i + 1} $result · 应有 ${size ?? "未知"} 字节');
        }
        lines.add(
          '$name · 核验一致 $count/${items.length} 条引用 · ${verified.length} 个文件 · $total 字节\n${details.join("\n")}',
        );
      }
      for (final (i, sources) in good.indexed) {
        if (sources.length == devices.length + 1) continue;
        lines.add(
          '#${i + 1} ${sources.isEmpty ? "无已核验来源，恢复能力未知" : "可恢复候选，仅从 ${sources.join("、")} 复核后另存"}${sources.length == 1 ? "，保护唯一核验通过的原件" : ""}',
        );
      }
      if (!await current()) return clear();

      void expire() {
        if (active && !locked) setState(() => report = '核验已过期，请重新检查');
      }

      status = '只读检查结束 · 异机待核验';
      final remaining = integrityRemaining(elapsed.elapsed);
      if (remaining == Duration.zero) {
        expire();
      } else {
        report = lines.join('\n');
        expiry = Timer(remaining, expire);
      }
    } catch (_) {
      clear();
    } finally {
      if (active) setState(() => busy = false);
    }
  }

  Future<void> load() async {
    busy = true;
    var missing = 0;
    try {
      if (!await trusted()) return clear();
      for (final row in await diaryRows(owner)) {
        if (!personalEligible(owner, row)) continue;
        for (final kind in ['照片', '视频']) {
          final video = kind == '视频';
          if (parent.choices[kind] != '自有设备') continue;
          final previous = inventory.length;
          await inventoryRow(row, kind);
          if (locked || !active) return;
          if (!row.containsKey(video ? 'video' : 'photo') &&
              !row.containsKey(video ? 'videoBytes' : 'photoHash')) {
            if (previous != inventory.length) missing++;
            continue;
          }
          if (!await permitted(kind)) throw StateError('scope');
          final original = await originalFor(owner, row, kind);
          if (original != null && original.cleaned) {
            retained.add(original.thumb);
            continue;
          }
          try {
            late Uint8List preview;
            if (video) {
              await readClip(owner, row['id'], () => active, (url) async {
                preview = await videoCover(url);
              });
            } else {
              final image = await decodePhoto(photo(row), preview: true);
              try {
                preview = (await image.toByteData(
                  format: ui.ImageByteFormat.png,
                ))!.buffer.asUint8List();
              } finally {
                image.dispose();
              }
            }
            if (!active || locked || !await nasEligible(owner, row)) {
              return clear();
            }
            entries.add((row: row, kind: kind, preview: preview));
          } catch (_) {
            missing++;
          }
        }
      }
      status = '本机预览 ${entries.length} 项 · 缺失或损坏 $missing 项';
    } catch (_) {
      return clear();
    }
    if (active) setState(() => busy = false);
  }

  Future<void> transfer(int index, bool write) async {
    setState(() {
      resetReport();
      busy = true;
      status = '正在核对原件';
    });
    final (:row, :kind, preview: _) = entries[index];
    try {
      final store = NasStore(
        Uri.parse(address.text.trim()),
        user.text,
        secret.text,
      );
      final video = kind == '视频';
      final bytes = video ? null : photo(row);
      final String hash = video
          ? row['video']
          : sha256.convert(bytes!).toString();
      final int size = video ? row['videoBytes'] : bytes!.length;
      Future<bool> current() async {
        try {
          if (await permitted(kind) &&
              await trusted() &&
              await nasEligible(owner, row) &&
              active &&
              !locked) {
            return true;
          }
        } catch (_) {
          /* Fail closed on account service errors. */
        }
        clear();
        return false;
      }

      if (!await current()) return;
      if (video && write) await backupClip(owner, row, (_) async {});
      await store.transfer(
        owner,
        kind,
        hash,
        size,
        current,
        write: !write
            ? null
            : (emit) async {
                if (video) {
                  await sendNasClip(owner, row, emit);
                } else {
                  await emit(bytes!);
                }
              },
      );
      if (!await current()) throw StateError('scope');
      status = '$kind #${index + 1} · NAS 原件读回一致 · $size 字节 · 异机待核验';
    } catch (_) {
      if (locked) return;
      status = '$kind #${index + 1} · NAS 原件暂不可用，请检查连接、权限、缺件或损坏。本机预览仍可看，未转存云端。';
    } finally {
      if (active) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: IdentityRepository.sessionRevision,
    builder: (_, value, child) => !active
        ? const SizedBox.shrink()
        : Scaffold(
            appBar: AppBar(title: const Text('自有 NAS')),
            body: locked
                ? const Text('权限已变更或无法核对，请返回重试')
                : SingleChildScrollView(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      children: [
                        const Text(
                          '未绑定时不会复制。填写自有 HTTPS WebDAV 专用目录，以 / 结尾。使用独立应用密码，仅本页使用。读回核验不会覆盖本机原件。',
                        ),
                        for (final (i, c) in [address, user, secret].indexed)
                          TextField(
                            controller: c,
                            onChanged: (_) => setState(() {
                              plan = null;
                              status = "";
                            }),
                            enabled: !busy,
                            obscureText: i == 2,
                            autocorrect: false,
                            enableSuggestions: false,
                            decoration: InputDecoration(
                              labelText: ['目录地址', 'NAS 用户名', '应用密码'][i],
                            ),
                          ),
                        Text(status),
                        const Text(
                          '个人原件按分块迁移。请保留目录及应用密码，查看原件时需重新输入。目标需支持 WebDAV 可用容量查询。',
                        ),
                        for (final action in [
                          '预览迁移',
                          '预览清理影响',
                          if (plan != null) cleaning ? '确认清理本机来源' : '一键迁移并核验',
                        ])
                          TextButton(
                            onPressed: busy
                                ? null
                                : () async {
                                    if (action == '确认清理本机来源') {
                                      final ok = await showDialog<bool>(
                                        context: context,
                                        builder: (c) => AlertDialog(
                                          title: const Text('本人再次确认移除本机原件？'),
                                          content: Text(status),
                                          actions: [
                                            TextButton(
                                              onPressed: () => Navigator.pop(c),
                                              child: const Text('取消'),
                                            ),
                                            TextButton(
                                              onPressed: () =>
                                                  Navigator.pop(c, true),
                                              child: const Text('本人确认清理'),
                                            ),
                                          ],
                                        ),
                                      );
                                      if (ok != true || !active || locked) {
                                        return;
                                      }
                                    }
                                    cleaning = action.contains('清理');
                                    await migrate(action);
                                  },
                            child: Text(action),
                          ),
                        const Text(
                          '按个人授权清单核对大小和 SHA-256。每台设备添加一个目录，同一目录更新凭据。目录可能位于同机，不计异机备份。结果仅代表本次读取，五分钟失效。',
                        ),
                        TextButton(
                          onPressed: busy ? null : addTarget,
                          child: const Text('添加核验目录'),
                        ),
                        for (final (i, target) in targets.keys.indexed)
                          TextButton(
                            onPressed: busy
                                ? null
                                : () => setState(() {
                                    targets.remove(target);
                                    resetReport();
                                    status = '已选 ${targets.length} 个目录';
                                  }),
                            child: Text('移除目录 ${i + 1} · $target'),
                          ),
                        FilledButton(
                          onPressed:
                              busy || targets.isEmpty || inventory.isEmpty
                              ? null
                              : inspectAll,
                          child: const Text('检查多设备副本完整性'),
                        ),
                        for (final thumb in retained) ...[
                          Image.memory(thumb, height: 100),
                          const Text('本机仅留缩略图 · 从日记连接 NAS 读取原件'),
                        ],
                        if (report.isNotEmpty) Text(report),
                        for (final (i, e) in entries.indexed) ...[
                          Image.memory(e.preview, height: 90),
                          Text(
                            '${e.kind} #${i + 1} · 本机缩略图 · ${e.row['time']}',
                          ),
                          Wrap(
                            children: [
                              for (final write in [true, false])
                                TextButton(
                                  onPressed: busy
                                      ? null
                                      : () => transfer(i, write),
                                  child: Text(
                                    '${write ? "复制并核验" : "读回核验"} ${e.kind} #${i + 1}',
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
          ),
  );
}

part of 'reminders.dart';

class _NasPage extends StatefulWidget {
  const _NasPage(this.parent, this.board);
  final _QuotaPageState parent;
  final LifeBoard board;
  @override
  State<_NasPage> createState() => _NasState();
}

class _NasState extends State<_NasPage> {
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
      for (final e in entries.toList()) {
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

  Future<void> load() async {
    busy = true;
    var missing = 0;
    try {
      if (!await trusted()) return clear();
      for (final row in await diaryRows(owner)) {
        if (!personalEligible(owner, row)) continue;
        for (final kind in ['照片', '视频']) {
          final video = kind == '视频';
          if (parent.choices[kind] != '自有设备' ||
              !row.containsKey(video ? 'video' : 'photo') &&
                  !row.containsKey(video ? 'videoBytes' : 'photoHash')) {
            continue;
          }
          if (!await permitted(kind)) throw StateError('scope');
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
      entries.clear();
      status = '请重新核对权限';
    }
    if (active) setState(() => busy = false);
  }

  Future<void> transfer(int index, bool write) async {
    setState(() {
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
                            enabled: !busy,
                            obscureText: i == 2,
                            autocorrect: false,
                            enableSuggestions: false,
                            decoration: InputDecoration(
                              labelText: ['目录地址', 'NAS 用户名', '应用密码'][i],
                            ),
                          ),
                        Text(status),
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

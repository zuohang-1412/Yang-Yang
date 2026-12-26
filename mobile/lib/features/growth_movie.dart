import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';
import 'package:video_player/video_player.dart';

import '../api/client.g.dart';
import 'identity/data/identity_repository.dart';
import 'diary_store.dart' show clipChannel;
import 'reminders.dart' show vault;

Future<bool> saveMovie({
  required Future<bool> Function() choose,
  required Future<void> Function() check,
  required Future<void> Function() write,
  required Future<void> Function(bool) finish,
}) async {
  await check();
  if (!await choose()) return false;
  var keep = false;
  try {
    await check();
    await write();
    await check();
    keep = true;
    return true;
  } finally {
    await finish(keep);
  }
}

class GrowthMovie extends StatefulWidget {
  const GrowthMovie({
    super.key,
    required this.home,
    required this.owner,
    required this.repo,
    required this.rows,
    this.pick,
    this.destination,
  });
  final Future<Object?> Function(String, Object?)? destination;
  final LocalFamily home;
  final String owner;
  final IdentityRepository repo;
  final List<Map<String, dynamic>> rows;
  final Future<XFile?> Function()? pick;
  @override
  State<GrowthMovie> createState() => _MovieState();
}

class _MovieState extends State<GrowthMovie> with WidgetsBindingObserver {
  final revision = IdentityRepository.sessionRevision.value;
  bool get active =>
      mounted && revision == IdentityRepository.sessionRevision.value;
  String get key =>
      'growth.${widget.owner}.${widget.home.familyId}.${widget.home.member}';
  final noPeople = <String>{};
  final selected = <String>[];
  final approvals = <String, PhotoPermissions>{};
  final photos = <String, Uint8List>{};
  String notice = '', audioDigest = '';
  bool busy = true, licensed = false, confirmed = false, cancelled = false;
  Uint8List? music, encoded;
  VideoPlayerController? player;
  File? temp;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(lock);
    restore();
  }

  void lock() {
    cancelled = true;
    clear();
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) player?.pause();
  }

  void clear() {
    final old = player, file = temp;
    player = null;
    temp = null;
    encoded = null;
    confirmed = false;
    () async {
      await old?.dispose();
      if (file != null && await file.exists()) await file.delete();
    }();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(lock);
    clear();
    super.dispose();
  }

  void guard() {
    if (!active || cancelled) throw StateError('cancel');
  }

  Future<void> run(Future<void> Function() action) async {
    if (!active || busy) return;
    setState(() {
      busy = true;
      notice = '';
      cancelled = false;
    });
    try {
      await action();
    } catch (_) {
      clear();
      notice = cancelled ? '已取消，草稿已保留' : '请重新核对照片、人物和音乐，或替换素材。';
    } finally {
      if (active) setState(() => busy = false);
    }
  }

  Future<void> restore() async {
    try {
      for (final row in widget.rows) {
        if (row['author'] != widget.owner ||
            row['journalFamily'] != null &&
                row['journalFamily'] != widget.home.familyId ||
            row['photo'] is! String ||
            row['trashedAt'] != null ||
            row['viewOnly'] == true ||
            row.containsKey('permissions') ||
            row.containsKey('exportAllowed') ||
            row.containsKey('revoked')) {
          continue;
        }
        final data = row['photo'] as String;
        if (row['photoHash'] != null &&
            sha256.convert(utf8.encode(data)).toString() != row['photoHash']) {
          continue;
        }
        photos[row['id']] = base64Decode(data);
      }
      final draft = jsonDecode(await vault.read(key: key) ?? '{}');
      audioDigest = draft['audio'] ?? '';
      for (final item in draft['frames'] ?? []) {
        final id = item['id'];
        if (photos.containsKey(id) && digest(id) == item['digest']) {
          selected.add(id);
        }
      }
      guard();
      for (final id in selected) {
        approvals[id] = await request(id);
      }
    } catch (_) {
      notice = '草稿中有素材需要重新核对。';
    } finally {
      if (active) setState(() => busy = false);
    }
  }

  String digest(String id) => sha256.convert(photos[id]!).toString();
  Future<void> persist() => vault.write(
    key: key,
    value: jsonEncode({
      'audio': audioDigest,
      'frames': [
        for (final id in selected) {'id': id, 'digest': digest(id)},
      ],
    }),
  );
  Future<PhotoPermissions> request(
    String id, {
    String subject = '',
    bool allow = false,
    String stamp = '',
  }) async {
    guard();
    final result = await widget.repo.authenticatedOwner(
      widget.owner,
      (api, t) => api.movieFrame(
        MovieFrame(
          family: widget.home.familyId,
          member: widget.home.member,
          record: id,
          digest: digest(id),
          subject: subject,
          allow: allow,
          revision: stamp,
        ),
        t,
      ),
    );
    guard();
    return result;
  }

  Future<void> toggle(String id) async {
    clear();
    noPeople.remove(id);
    if (!selected.remove(id)) {
      if (selected.length >= 3 ||
          selected.any((e) => digest(e) == digest(id))) {
        notice = '请先移除一张，再选不同的原片。';
        return;
      }
      approvals[id] = await request(id);
      selected.add(id);
    }
    await persist();
  }

  bool get ready =>
      licensed &&
      music != null &&
      selected.length == 3 &&
      selected.every((id) {
        final rows = approvals[id]?.subjects;
        return rows != null &&
            (rows.isNotEmpty || noPeople.contains(id)) &&
            rows.every((r) => r.allowed && r.eligible);
      });
  Future<void> verify() async {
    guard();
    if (!ready || audioDigest != sha256.convert(music!).toString()) {
      throw StateError('music');
    }
    for (final id in selected) {
      final stamp = approvals[id]!.revision;
      final state = await request(
        id,
        stamp: stamp,
        allow: noPeople.contains(id),
      );
      if (state.revision != stamp || state.subjects.any((r) => !r.allowed)) {
        throw StateError('permission');
      }
    }
    guard();
  }

  Future<void> audio() async {
    final file =
        await (widget.pick?.call() ??
            openFile(
              acceptedTypeGroups: [
                const XTypeGroup(
                  label: 'M4A',
                  extensions: ['m4a'],
                  uniformTypeIdentifiers: ['public.mpeg-4-audio'],
                  mimeTypes: ['audio/mp4'],
                ),
              ],
            ));
    if (file == null) return;
    if (await file.length() > 24000000) throw StateError('size');
    final bytes = await file.readAsBytes();
    guard();
    clear();
    licensed = false;
    music = bytes;
    audioDigest = sha256.convert(bytes).toString();
    await persist();
  }

  Future<void> preview() async {
    clear();
    await verify();
    final bytes = await clipChannel
        .invokeMethod<Uint8List>('growthMovie', {
          'images': [for (final id in selected) photos[id]!],
          'music': music,
        })
        .timeout(const Duration(seconds: 60));
    await verify();
    final dir = await getTemporaryDirectory();
    guard();
    final folder = await Directory('${dir.path}/growth-preview')
        .create(recursive: true);
    guard();
    final file = File('${folder.path}/Growth-${const Uuid().v4()}.mp4');
    try {
      await file.writeAsBytes(bytes!);
    } catch (_) {
      if (await file.exists()) await file.delete();
      rethrow;
    }
    if (!active || cancelled) {
      await file.delete();
      return;
    }
    temp = file;
    final controller = VideoPlayerController.file(file);
    player = controller;
    await controller.initialize();
    await verify();
    encoded = bytes;
    await controller.play();
  }

  Future<void> export() async {
    Future<Object?> send(String method, [Object? args]) =>
        widget.destination?.call(method, args) ??
        clipChannel.invokeMethod<Object?>(method, args);
    await player?.pause();
    final ok = await saveMovie(
      choose: () async => await send('pickStories') == true,
      check: () async {
        if (!confirmed) throw StateError('confirmation');
        await verify();
      },
      write: () async {
        guard();
        await send('writeStory', {
          'name': 'Growth.mp4',
          'bytes': encoded!,
          'append': false,
        });
      },
      finish: (keep) async {
        await send('finishStories', keep);
      },
    );
    clear();
    notice = ok ? '已另存 Growth.mp4。由你决定交给谁，已另存的副本无法收回。' : '已取消，保留草稿';
  }

  @override
  Widget build(BuildContext context) {
    if (!active) return const Scaffold(body: Center(child: Text('账号已变化，请返回。')));
    return Scaffold(
      appBar: AppBar(title: const Text('制作成长 MV')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('${widget.home.name} · 按顺序选 3 张原片，每张 3 秒。点已选照片可移除。'),
            const Text('可选自己的无人原片，或能逐人确认的孩子照片。若画面有未标记人员、住址或学校，请更换照片。'),
            if (photos.isEmpty && !busy) const Text('请先在相册添加照片，如有人物请如实标记。'),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final id in photos.keys)
                  InkWell(
                    key: ValueKey('frame-$id'),
                    onTap: busy ? null : () => run(() => toggle(id)),
                    child: Column(
                      children: [
                        Image.memory(
                          photos[id]!,
                          width: 88,
                          height: 88,
                          cacheWidth: 176,
                          fit: BoxFit.cover,
                        ),
                        Text(
                          selected.contains(id)
                              ? '第 ${selected.indexOf(id) + 1} 张'
                              : '选择',
                        ),
                      ],
                    ),
                  ),
              ],
            ),
            for (final id in selected) ...[
              Text('第 ${selected.indexOf(id) + 1} 张 · 单独允许导出，预览分享许可无效'),
              if (approvals[id]?.subjects.isEmpty == true)
                CheckboxListTile(
                  title: const Text('确认这是我的原片，画面中没有人物，可用于导出'),
                  value: noPeople.contains(id),
                  onChanged: busy
                      ? null
                      : (v) => setState(() {
                          clear();
                          if (v == true) {
                            noPeople.add(id);
                          } else {
                            noPeople.remove(id);
                          }
                        }),
                ),
              for (final r in approvals[id]?.subjects ?? <PhotoSubject>[])
                ListTile(
                  title: Text(r.name),
                  trailing: TextButton(
                    onPressed: busy || !r.eligible
                        ? null
                        : () => run(() async {
                            clear();
                            approvals[id] = await request(
                              id,
                              subject: r.key,
                              allow: !r.allowed,
                              stamp: approvals[id]!.revision,
                            );
                          }),
                    child: Text(r.allowed ? '撤回导出' : '允许导出'),
                  ),
                ),
            ],
            OutlinedButton(
              onPressed: busy ? null : () => run(audio),
              child: Text(
                music != null
                    ? '替换音乐'
                    : audioDigest.isEmpty
                    ? '选择本机音乐'
                    : '重新选择草稿音乐',
              ),
            ),
            const Text('AAC 编码的 M4A，至少 9 秒，最大 24 MB。仅使用前 9 秒。'),
            CheckboxListTile(
              title: const Text('我拥有这段音乐或已获配乐及导出授权'),
              value: licensed,
              onChanged: busy || music == null
                  ? null
                  : (v) => setState(() {
                      clear();
                      licensed = v == true;
                    }),
            ),
            FilledButton(
              onPressed: busy || !ready ? null : () => run(preview),
              child: const Text('本机预览'),
            ),
            if (encoded != null) ...[
              AspectRatio(aspectRatio: 1, child: VideoPlayer(player!)),
              TextButton(
                onPressed: busy
                    ? null
                    : () async {
                        await player?.seekTo(Duration.zero);
                        await player?.play();
                      },
                child: const Text('重播'),
              ),
              CheckboxListTile(
                title: const Text('已核对三张原片、全部人物及音乐许可。成片不含定位和照护备注。'),
                value: confirmed,
                onChanged: busy
                    ? null
                    : (v) => setState(() => confirmed = v == true),
              ),
              FilledButton(
                onPressed: confirmed && !busy ? () => run(export) : null,
                child: const Text('另存 MP4'),
              ),
            ],
            if (busy) const LinearProgressIndicator(),
            if (busy || encoded != null)
              TextButton(
                onPressed: () => setState(() {
                  cancelled = true;
                  clear();
                  notice = '已取消，草稿已保留';
                }),
                child: const Text('取消制作'),
              ),
            if (notice.isNotEmpty) Text(notice),
          ],
        ),
      ),
    );
  }
}

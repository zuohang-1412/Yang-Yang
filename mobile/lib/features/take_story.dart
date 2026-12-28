import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:uuid/uuid.dart';

import '../api/client.g.dart';
import 'archive_package.dart' show shareArchive, archiveRecovery;
import 'diary.dart' show ownWrittenWork;
import 'diary_store.dart' show diaryRows;
import 'identity/data/identity_repository.dart';
import 'story_package.dart';

Future<void> Function(File)? storyDestination;
Future<XFile?> Function()? storyPicker;

bool portableWork(Map<String, dynamic> row, String owner) =>
    ownWrittenWork(row, owner) &&
    ![
      'permissions',
      'exportAllowed',
      'revoked',
      'expiresAt',
      'journalPeople',
      '_clip',
      'audio',
      'attachment',
    ].any(row.containsKey) &&
    row['viewOnly'] != true;

PortableStory receivedStory(GiftPage page) {
  final raw = {'影像', '语音', '视频'}.contains(page.kind)
      ? base64Decode(page.value)
      : utf8.encode(page.value);
  if (raw.isEmpty || sha256.convert(raw).toString() != page.digest) {
    throw const FormatException();
  }
  final ext = switch (page.kind) {
    '影像' => raw.first == 137 ? 'png' : 'jpg',
    '语音' => raw.first == 82 ? 'wav' : 'm4a',
    '视频' => 'mp4',
    '文字' || '家书' || '成长里程碑' || '身高体重变化' => 'txt',
    _ => throw const FormatException(),
  };
  return PortableStory(
    '已接收副本',
    page.author,
    page.occurred,
    page.source,
    page.kind,
    ext,
    raw,
  );
}

class StoryExport extends StatefulWidget {
  const StoryExport(this.repo, this.owner, {super.key});
  final IdentityRepository repo;
  final String owner;
  @override
  State<StoryExport> createState() => _StoryExportState();
}

class _StoryExportState extends State<StoryExport> with WidgetsBindingObserver {
  final revision = IdentityRepository.sessionRevision.value;
  int epoch = 0;
  bool busy = false;
  String note = '';
  Map<String, PortableStory> choices = {};
  final selected = <String>{};
  List<PortableStory>? opened;
  bool preview = false;
  bool picking = false;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(clear);
    run(load);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(clear);
    super.dispose();
  }

  void clear() {
    epoch++;
    setState(() {
      busy = false;
      choices = {};
      selected.clear();
      opened = null;
      preview = false;
      note = '请刷新后重新核对';
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (picking && state != AppLifecycleState.detached) return;
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      clear();
    }
  }

  Future<void> run(Future<void> Function(bool Function()) work) async {
    if (busy || revision != IdentityRepository.sessionRevision.value) return;
    final ticket = ++epoch;
    bool live() => mounted && ticket == epoch;
    setState(() {
      busy = true;
      note = '';
      opened = null;
    });
    try {
      await work(live);
    } catch (_) {
      if (live()) {
        clear();
        note = '授权变化、文件缺件或损坏，或操作中断。请核对原件后重试';
      }
    } finally {
      if (live()) setState(() => busy = false);
    }
  }

  Future<Map<String, PortableStory>> collect(bool Function() live) async {
    final owner = widget.owner;
    final repo = widget.repo;
    final local = await diaryRows(owner);
    final result = <String, PortableStory>{};
    return repo.authenticatedOwner(owner, (api, t) async {
      final age = await api.myAgeMode(t);
      if (age.owner != owner ||
          !(age.mode.isEmpty || age.mode == 'ordinary' && age.independent)) {
        throw StateError('age');
      }
      final profile = await api.myProfile(t);
      final board = await api.giftBoard(t);
      for (final row in local.where((e) => portableWork(e, owner))) {
        if (!live()) throw StateError('session');
        final id = row['id'] as String;
        final value = await api.readPrivateRecord(
          RecordKey(kind: 'diary', record: id),
          t,
        );
        final r = jsonDecode(value.payload) as Map<String, dynamic>;
        if (!portableWork(r, owner) ||
            value.record != id ||
            value.kind != 'diary') {
          continue;
        }
        result['work:$id'] = PortableStory(
          '本人作品',
          profile.nickname,
          r['occurredAt'] ?? r['time'],
          '个人空间',
          r['title'] ?? '日记',
          'txt',
          utf8.encode(r['body']),
        );
      }

      for (final n in board.archives) {
        if (!live()) throw StateError('session');
        final receipt = await api.giftInvite(
          GiftInvite(
            family: n.family,
            recipient: n.recipient,
            ref: n.ref,
            action: 'export',
          ),
          t,
        );
        if (receipt.ref != n.ref) {
          throw const FormatException();
        }
        for (final (index, p) in receipt.pages.indexed) {
          final item = receivedStory(p);

          result['copy:${n.ref}:$index:${p.digest}'] = item;
        }
      }
      return result;
    });
  }

  Future<void> load(bool Function() live) async {
    final data = await collect(live);
    if (live()) {
      choices = data;
      selected.clear();
      preview = false;
      note = data.isEmpty ? '暂无可导出的作品或副本' : '';
    }
  }

  List<PortableStory> picked(Map<String, PortableStory> data) => [
    for (final id in selected) data[id]!,
  ];
  Future<void> save(bool Function() live) async {
    final fresh = await collect(live);
    if (!live()) return;
    final files = storyFiles(picked(fresh));
    if (ascii.decode(files['manifest.sha256']!) !=
        ascii.decode(storyFiles(picked(choices))['manifest.sha256']!)) {
      throw StateError('changed');
    }
    await archiveRecovery;
    final temp = await (await getTemporaryDirectory()).createTemp(
      'yy-export-story-',
    );
    try {
      final file = await File('${temp.path}/story-${const Uuid().v4()}.zip')
          .writeAsBytes(packStory(files), flush: true);
      readStory(await file.readAsBytes());
      if (!live() || !mounted) return;
      if (storyDestination != null) {
        await storyDestination!(file);
      } else {
        final box = context.findRenderObject() as RenderBox;
        await shareArchive(
          file,
          () => SharePlus.instance.share(
            ShareParams(
              files: [XFile(file.path)],
              sharePositionOrigin: box.localToGlobal(Offset.zero) & box.size,
            ),
          ),
        );
      }
      if (live()) {
        note = '请在目标设备打开故事包核对，尚未确认异机备份';
        preview = false;
        selected.clear();
      }
    } finally {
      await temp.delete(recursive: true);
    }
  }

  Future<void> inspect(bool Function() live) async {
    choices = {};
    preview = false;
    selected.clear();
    picking = true;
    XFile? file;
    try {
      file =
          await (storyPicker?.call() ??
              openFile(
                acceptedTypeGroups: [
                  const XTypeGroup(
                    label: 'ZIP',
                    extensions: ['zip'],
                    uniformTypeIdentifiers: ['public.zip-archive'],
                  ),
                ],
              ));
    } finally {
      picking = false;
    }
    if (file == null || !live()) return;
    if (await file.length() > storyLimit + 2097152) {
      throw const FormatException();
    }
    final data = readStory(await file.readAsBytes());
    if (live()) {
      opened = data;
      note = '已核对 ${data.length} 件原件及清单';
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('带走自己的故事')),
    body: SingleChildScrollView(
      child: Column(
        children: [
          const Text('仅本人文字作品和单独获准导出的已接收副本。导出不退出原家庭。ZIP 未加密，另存后无法收回，请妥善保管。'),
          if (busy) const Text('正在核对…'),
          Text(note),
          TextButton(
            onPressed: busy ? null : () => run(load),
            child: const Text('刷新可选作品'),
          ),
          TextButton(
            onPressed: busy ? null : () => run(inspect),
            child: const Text('打开故事包'),
          ),
          if (opened != null || preview) ...[
            for (final item in opened ?? picked(choices)) ...[
              Text('${item.kind} · ${item.title}'),
              Text('${item.author} · ${item.date}'),
              Text('来源 ${item.source}'),
              Text(
                '${item.bytes.length} 字节 · SHA-256 ${sha256.convert(item.bytes)}',
              ),
              if (item.ext == 'txt')
                Text(utf8.decode(item.bytes))
              else if ({'png', 'jpg'}.contains(item.ext))
                Image.memory(
                  Uint8List.fromList(item.bytes),
                  height: 140,
                  errorBuilder: (_, _, _) => const Text('无法显示图片'),
                ),
            ],
            if (opened == null)
              FilledButton(
                onPressed: busy ? null : () => run(save),
                child: Text('确认导出 ${selected.length} 件'),
              ),
            TextButton(
              onPressed: busy
                  ? null
                  : () => setState(() {
                      preview = false;
                      opened = null;
                      selected.clear();
                      note = '';
                    }),
              child: Text(opened == null ? '取消导出' : '关闭故事包'),
            ),
          ] else ...[
            for (final e in choices.entries)
              CheckboxListTile(
                title: Text('${e.value.kind} · ${e.value.title}'),
                subtitle: Text('${e.value.author} · ${e.value.date}'),
                value: selected.contains(e.key),
                onChanged: busy
                    ? null
                    : (v) => setState(() {
                        if (v == true) {
                          selected.add(e.key);
                        } else {
                          selected.remove(e.key);
                        }
                      }),
              ),
            FilledButton(
              onPressed: busy || selected.isEmpty
                  ? null
                  : () => setState(() {
                      final size = picked(choices)
                          .fold<int>(0, (a, b) => a + b.bytes.length);
                      if (size > storyLimit || selected.length > 200) {
                        note = '每批最多 200 件、32 MiB，请减少勾选后分批导出';
                        return;
                      }
                      note = '';
                      preview = true;
                    }),
              child: const Text('预览导出清单'),
            ),
          ],
        ],
      ),
    ),
  );
}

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
import '../api/transport.dart';
import 'archive_package.dart' show shareArchive, archiveRecovery;
import 'diary.dart' show ownWrittenWork;
import 'exit_package.dart' show probeArchiveVideo;
import 'offline_record.dart' show decodePhoto;
import 'identity/data/identity_repository.dart';
import 'story_package.dart';
import 'interests.dart' show validRecording;
import 'family_gift.dart' show ContributionPlayer;

Future<void> Function(File)? storyDestination;
Future<XFile?> Function()? storyPicker;
Future<XFile?> Function()? originalPicker;

Future<PortableStory> readOriginal(
  XFile file,
  int number,
  String date,
  int remaining,
) async {
  final ext = file.name.split('.').last.toLowerCase();
  final label = '本人原件 $number';
  try {
    final size = await file.length();
    if (size == 0) throw StoryFileIssues(['$label 缺少原件']);
    if (size > remaining) throw StoryFileIssues(['$label 超过本批 32 MiB 上限']);
    final bytes = await file.readAsBytes();
    if (bytes.length != size) throw const FormatException();
    final kind = switch (ext) {
      'txt' when utf8.decode(bytes).trim().isNotEmpty => '文字',
      'wav' when validRecording(bytes) => '语音',
      'mp4' || 'mov'
          when size >= 12 && String.fromCharCodes(bytes, 4, 8) == 'ftyp' =>
        '视频',
      'jpg' || 'jpeg' when bytes.first == 255 => '原图',
      'png' when bytes.first == 137 => '原图',
      _ => throw const FormatException(),
    };
    await checkMedia(ext, bytes);
    return PortableStory(
      kind,
      '本人',
      date,
      '本机自选 · 日期为选入时间',
      label,
      ext == 'jpeg' ? 'jpg' : ext,
      bytes,
    );
  } on StoryFileIssues {
    rethrow;
  } on FileSystemException {
    throw StoryFileIssues(['$label 缺少原件或无法读取']);
  } catch (_) {
    throw StoryFileIssues(['$label 损坏或格式不支持']);
  }
}

Future<void> checkMedia(String ext, Uint8List bytes) async {
  if ({'png', 'jpg', 'jpeg'}.contains(ext)) {
    if (ext == 'png'
        ? bytes.length < 33 ||
              String.fromCharCodes(bytes, bytes.length - 8, bytes.length - 4) !=
                  'IEND'
        : bytes.length < 4 ||
              bytes[bytes.length - 2] != 255 ||
              bytes.last != 217) {
      throw const FormatException();
    }
    (await decodePhoto(bytes, preview: true, legacy: true)).dispose();
  } else if ({'mov', 'mp4'}.contains(ext)) {
    if (bytes.length < 24 || String.fromCharCodes(bytes, 4, 8) != 'ftyp') {
      throw const FormatException();
    }
    await probeArchiveVideo(bytes);
  } else if (ext == 'wav' && !validRecording(bytes)) {
    throw const FormatException();
  }
}

Future<String?> availableStoryPayload(Future<String> Function() read) async {
  try {
    final payload = await read();
    return payload.isEmpty ? null : payload;
  } on ApiFailure catch (e) {
    if (e.code != 'record_missing') rethrow;
    return null;
  }
}

List<String> missingSelections(
  Iterable<String> wanted,
  Set<String> available,
) => [
  for (final (i, key) in wanted.indexed)
    if (!available.contains(key)) '第 ${i + 1} 件缺少原件或授权已变化',
];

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

Map<int, PortableStory> checkStoryOriginals(
  int number,
  List<GiftPage> pages,
  List<String> issues,
) {
  final result = <int, PortableStory>{};
  // An empty response can mean no current export grant.
  for (final (index, page) in pages.indexed) {
    final label = '副本 $number 第 ${index + 1} 件（${page.kind}）';
    if (page.value.isEmpty) {
      issues.add('$label缺少原件');
      continue;
    }
    try {
      result[index] = receivedStory(page);
    } on FormatException {
      issues.add('$label原件损坏');
    }
  }
  return result;
}

class StoryExport extends StatefulWidget {
  const StoryExport(this.repo, this.owner, {super.key});
  const StoryExport.offline({super.key}) : repo = null, owner = '';
  final IdentityRepository? repo;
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
  List<StoryLinkRow> links = [];
  final originals = <String, XFile>{};
  String? draftRef;
  bool preview = false;
  bool picking = false;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(clear);
    if (widget.repo != null) run(load);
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
      links = [];
      originals.clear();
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
    } on StoryFileIssues catch (error) {
      if (live()) {
        clear();
        note = [
          '缺件或损坏，未打开或导出故事包',
          ...error.details,
          '请核对原设备上的原件，重新导出或复制完整故事包后重试',
        ].join('\n');
      }
    } catch (_) {
      if (live()) {
        clear();
        note = '授权变化、文件缺件或损坏，或操作中断。请核对原件后重试';
      }
    } finally {
      if (live()) setState(() => busy = false);
    }
  }

  Future<Map<String, PortableStory>> collect(
    bool Function() live, {
    Iterable<String> requested = const [],
  }) async {
    final owner = widget.owner;
    final repo = widget.repo!;

    final result = <String, PortableStory>{};
    return repo.authenticatedOwner(owner, (api, t) async {
      final age = await api.myAgeMode(t);
      if (age.owner != owner ||
          !(age.mode.isEmpty || age.mode == 'ordinary' && age.independent)) {
        throw StateError('age');
      }
      final profile = await api.myProfile(t);
      final board = await api.giftBoard(t);
      final ids = {
        for (final row in (await api.privateRecordIndex(t)).items)
          if (!row.deleted && row.kind == 'diary') row.record,
        for (final key in requested.where((k) => k.startsWith('work:')))
          key.substring(5),
      };
      for (final id in ids) {
        if (!live()) throw StateError('session');
        final payload = await availableStoryPayload(() async {
          final value = await api.readPrivateRecord(
            RecordKey(kind: 'diary', record: id),
            t,
          );
          if (value.record != id || value.kind != 'diary') {
            throw const FormatException();
          }
          return value.payload;
        });
        if (payload == null) continue;
        final r = jsonDecode(payload) as Map<String, dynamic>;
        if (!portableWork(r, owner)) {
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

      final issues = <String>[];
      for (final (position, n) in board.archives.indexed) {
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
        final checked = checkStoryOriginals(
          position + 1,
          receipt.pages,
          issues,
        );
        for (final entry in checked.entries) {
          final index = entry.key;
          result['copy:${n.ref}:$index:${receipt.pages[index].digest}'] =
              entry.value;
        }
      }
      if (issues.isNotEmpty) throw StoryFileIssues(issues);
      return result;
    });
  }

  Future<StoryLinkResult> updateLinks(
    String action,
    String ref,
    bool Function() live, [
    String selection = '',
  ]) async {
    if (!live()) throw StateError('session');
    final result = await widget.repo!.authenticatedOwner(
      widget.owner,
      (api, token) => api.storyLinks(
        StoryLinkRequest(action: action, ref: ref, selection: selection),
        token,
      ),
    );
    if (!live()) throw StateError('session');
    links = result.links;
    return result;
  }

  Future<void> receive(String ref, bool Function() live) async {
    final result = await updateLinks('claim', ref, live);
    final selection = jsonDecode(result.selection) as Map<String, dynamic>;
    final keys = List<String>.from(selection['keys']);
    if (keys.isEmpty ||
        keys.length > 200 ||
        keys.toSet().length != keys.length) {
      throw const FormatException();
    }
    final data = await collect(live, requested: keys);
    if (!live()) return;
    final missing = missingSelections(keys, data.keys.toSet());
    if (missing.isNotEmpty) throw StoryFileIssues(missing);
    final items = keys.map((key) => data[key]!).toList();
    if (ascii.decode(storyFiles(items)['manifest.sha256']!) !=
        selection['stamp']) {
      throw const FormatException();
    }
    opened = items;
    note = '已接收并重新核对 ${items.length} 件。仅在当前页面试读。';
  }

  Future<void> load(bool Function() live) async {
    await updateLinks('list', '', live);
    final data = await collect(live);
    if (live()) {
      originals.clear();
      choices = data;
      selected.clear();
      preview = false;
      note = data.isEmpty ? '暂无可导出的作品或副本' : '';
    }
  }

  List<PortableStory> picked(Map<String, PortableStory> data) => [
    for (final id in selected) data[id]!,
  ];
  Future<void> addOriginal(bool Function() live) async {
    picking = true;
    XFile? file;
    try {
      file =
          await (originalPicker?.call() ??
              openFile(
                acceptedTypeGroups: [
                  const XTypeGroup(
                    label: '本人原件',
                    extensions: [
                      'txt',
                      'png',
                      'jpg',
                      'jpeg',
                      'wav',
                      'mp4',
                      'mov',
                    ],
                    uniformTypeIdentifiers: [
                      'public.plain-text',
                      'public.png',
                      'public.jpeg',
                      'com.microsoft.waveform-audio',
                      'public.mpeg-4',
                      'com.apple.quicktime-movie',
                    ],
                  ),
                ],
              ));
    } finally {
      picking = false;
    }
    if (!live() || file == null) return;
    final id = 'local:${originals.length + 1}';
    final used = originals.keys.fold<int>(
      0,
      (n, k) => n + choices[k]!.bytes.length,
    );
    final item = await readOriginal(
      file,
      originals.length + 1,
      DateTime.now().toIso8601String(),
      storyLimit - used,
    );
    if (!live()) return;
    originals[id] = file;
    choices[id] = item;
    selected.add(id);
    note = '已选入 ${item.title}，请核对后导出';
  }

  Future<void> save(bool Function() live, {bool link = false}) async {
    final fresh = await collect(live);
    if (!live()) return;
    final issues = <String>[];
    for (final (index, id) in selected.indexed) {
      if (!live()) return;
      if (originals.containsKey(id)) {
        if (link) throw StateError('local only');
        final before = choices[id]!;
        try {
          final item = await readOriginal(
            originals[id]!,
            int.parse(id.substring(6)),
            before.date,
            before.bytes.length,
          );
          if (sha256.convert(item.bytes) != sha256.convert(before.bytes)) {
            issues.add('${before.title} 原件已变化');
          }
          fresh[id] = item;
        } on StoryFileIssues catch (e) {
          issues.addAll(e.details);
        }
      } else if (!fresh.containsKey(id)) {
        issues.add('第 ${index + 1} 件缺少原件或授权已变化');
      }
    }
    if (!live()) return;
    if (issues.isNotEmpty) throw StoryFileIssues(issues);
    final files = storyFiles(picked(fresh));
    if (ascii.decode(files['manifest.sha256']!) !=
        ascii.decode(storyFiles(picked(choices))['manifest.sha256']!)) {
      throw StateError('changed');
    }
    if (link) {
      final selection = jsonEncode({
        'keys': selected.toList(),
        'stamp': ascii.decode(files['manifest.sha256']!),
      });
      await updateLinks('create', draftRef!, live, selection);
      if (!live()) return;
      note = '已创建迁机链接，请在本人另一可信会话领取';
      preview = false;
      selected.clear();
      return;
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
    originals.clear();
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
    final issues = <String>[];
    for (final (i, item) in data.indexed) {
      if (!live()) return;
      try {
        await checkMedia(item.ext, Uint8List.fromList(item.bytes));
      } catch (_) {
        issues.add('${i + 1}.${item.ext} 无法解码或播放');
      }
    }
    if (issues.isNotEmpty) throw StoryFileIssues(issues);
    if (live()) {
      opened = data;
      note = '已核对 ${data.length} 件原件及清单';
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(widget.repo == null ? '离线试读故事包' : '带走自己的故事')),
    body: SingleChildScrollView(
      child: Column(
        children: [
          if (widget.repo == null)
            const Text('仅打开可信来源的故事包。离线核对文件完整性，不恢复账号或共享权限。')
          else
            const Text('仅本人文字作品和单独获准导出的已接收副本。导出不退出原家庭。ZIP 未加密，另存后无法收回，请妥善保管。'),
          if (busy) const Text('正在核对…'),
          Text(note),
          if (widget.repo != null)
            TextButton(
              onPressed: busy ? null : () => run(load),
              child: const Text('刷新可选作品'),
            ),
          TextButton(
            onPressed: busy ? null : () => run(inspect),
            child: const Text('打开故事包'),
          ),
          if (opened != null || preview) ...[
            if (opened != null) const Text('清单核对通过。请逐件播放，确认声音和画面。'),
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
                )
              else if (opened != null)
                ContributionPlayer(
                  base64Encode(item.bytes),
                  key: ObjectKey(item),
                  video: {'mp4', 'mov'}.contains(item.ext),
                  mediaExtension: item.ext,
                ),
            ],
            if (opened == null && !selected.any(originals.containsKey)) ...[
              const Text('迁机链接只发送选择清单，需本人另一个可信会话联网重新核权。接收后无法撤回，已另存副本也无法收回。'),
              TextButton(
                onPressed: busy
                    ? null
                    : () => run((live) => save(live, link: true)),
                child: const Text('创建本人迁机链接'),
              ),
            ],
            if (opened == null)
              FilledButton(
                onPressed: busy ? null : () => run((live) => save(live)),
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
          ] else if (widget.repo != null) ...[
            const Text(
              '仅选择本人有权带走的原件。文字、照片、WAV 和视频保留原始字节及可能的位置等元数据，只随未加密 ZIP 导出，不上传到链接。',
            ),
            TextButton(
              onPressed: busy || originals.length >= 200
                  ? null
                  : () => run(addOriginal),
              child: const Text('选择本人原件'),
            ),
            if (links.isNotEmpty) const Text('本人迁机链接 · 撤回仅阻止未接收的链接，不能收回另存副本'),
            for (final row in links) ...[
              Text(
                '链接 ${row.ref} · ${switch (row.state) {
                  'pending' => '待接收',
                  'withdrawn' => '已撤回',
                  _ => '已接收',
                }}',
              ),
              if (row.state == 'pending')
                TextButton(
                  onPressed: busy
                      ? null
                      : () => run((live) async {
                          await updateLinks('withdraw', row.ref, live);
                          if (live()) note = '已撤回这一条链接';
                        }),
                  child: const Text('撤回此链接'),
                ),
              if (row.state == 'pending' && !row.sentHere || row.receivedHere)
                TextButton(
                  onPressed: busy
                      ? null
                      : () => run((live) => receive(row.ref, live)),
                  child: Text(row.receivedHere ? '重新核对原件' : '接收此链接'),
                ),
            ],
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
                      draftRef = const Uuid().v4();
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

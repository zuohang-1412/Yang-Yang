import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:uuid/uuid.dart';

import '../api/client.g.dart';
import 'archive_package.dart' show shareArchive, archiveRecovery;
import 'family_gift.dart' show ContributionPlayer;
import 'identity/data/identity_repository.dart';
import 'story_package.dart' show packStory;

Future<XFile?> Function()? oralPicker;
Future<void> Function(File)? oralDestination;

Uint8List oralPackage(List<OralClip> clips) {
  if (clips.isEmpty ||
      clips.any((c) => c.pending || !c.transfer || c.mine || c.audio.isEmpty)) {
    throw StateError('consent');
  }
  final files = <String, List<int>>{};
  final index = <Map<String, String>>[];
  for (final c in clips) {
    final name = 'clip-${index.length + 1}.wav';
    files[name] = base64Decode(c.audio);
    index.add({
      '原声': name,
      '讲述人': c.speaker,
      '整理人': c.editor,
      '保存时间': c.recorded,
      '文字': c.transcript,
      '用途': '仅供转交，不含记忆馆展示许可',
    });
  }
  files['index.json'] = utf8.encode(jsonEncode(index));
  return packStory(files);
}

Future<void> sendOralPackage(
  Directory root,
  Uint8List bytes,
  bool Function() live,
  Future<void> Function(File) send,
) async {
  final dir = await root.createTemp('yy-export-oral-');
  try {
    final file = await File('${dir.path}/oral-${const Uuid().v4()}.zip')
        .writeAsBytes(bytes, flush: true);
    if (!live()) throw TimeoutException('export');
    await send(file);
  } finally {
    await dir.delete(recursive: true);
  }
}

class OralButton extends StatelessWidget {
  const OralButton(this.family, {super.key});
  final String family;
  @override
  Widget build(BuildContext context) => TextButton.icon(
    icon: const Icon(Icons.mic_none),
    label: const Text('家庭口述史'),
    onPressed: () => Navigator.push(
      context,
      MaterialPageRoute<void>(builder: (_) => _History(family)),
    ),
  );
}

class _History extends ConsumerStatefulWidget {
  const _History(this.family);
  final String family;
  @override
  ConsumerState<_History> createState() => _Page();
}

class _Page extends ConsumerState<_History> with WidgetsBindingObserver {
  final revision = IdentityRepository.sessionRevision.value;
  final scope = IdentityRepository.receiptScope.value;
  late final repo = ref.read(identityProvider);
  final text = TextEditingController();
  final selected = <String>{};
  OralBoard? board;
  List<OralClip> preview = [];
  String? playing, draft, confirming;
  String audio = '', note = '';
  Timer? refresh, expiry;
  int sequence = 0;
  bool busy = false, solo = false;
  bool get same =>
      mounted &&
      revision == IdentityRepository.sessionRevision.value &&
      scope == IdentityRepository.receiptScope.value;
  bool get active =>
      same &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(lock);
    IdentityRepository.receiptScope.addListener(lock);
    load();
  }

  void clearDraft() {
    draft = null;
    audio = '';
    text.clear();
    solo = false;
  }

  void clear() {
    board = null;
    preview = [];
    playing = null;
    selected.clear();
    confirming = null;
    clearDraft();
  }

  void stop() {
    sequence++;
    refresh?.cancel();
    expiry?.cancel();
  }

  void lock() {
    stop();
    setState(() {
      clear();
      busy = false;
      note = '请重新核对身份和授权';
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (active) {
      load();
    } else {
      lock();
    }
  }

  @override
  void dispose() {
    stop();
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(lock);
    IdentityRepository.receiptScope.removeListener(lock);
    text.dispose();
    super.dispose();
  }

  Future<void> pick(OralClip c) async {
    try {
      final file =
          await (oralPicker?.call() ??
              openFile(
                acceptedTypeGroups: [
                  const XTypeGroup(
                    label: 'WAV',
                    extensions: ['wav'],
                    uniformTypeIdentifiers: ['com.microsoft.waveform-audio'],
                  ),
                ],
              ));
      if (file == null || !same) return;
      if (await file.length() > 960044) throw const FormatException();
      final bytes = await file.readAsBytes();
      if (!active) return;
      await load();
      if (!active ||
          board?.items.any((x) => x.ref == c.ref && x.mine && x.pending) !=
              true) {
        return;
      }
      setState(() {
        clearDraft();
        draft = c.ref;
        audio = base64Encode(bytes);
        note = '';
      });
    } catch (_) {
      if (active) setState(() => note = '请选用 30 秒内的单声道 WAV');
    }
  }

  Future<void> deliver(List<OralClip> clips, bool Function() live) async {
    final bytes = oralPackage(clips);
    await archiveRecovery;
    await sendOralPackage(await getTemporaryDirectory(), bytes, live, (
      file,
    ) async {
      if (!mounted) throw TimeoutException('export');
      if (oralDestination != null) {
        await oralDestination!(file);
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
    });
  }

  Future<void> load([String op = 'list', OralClip? c, String peer = '']) async {
    if (!active) return;
    final id = ++sequence;
    refresh?.cancel();
    final watch = Stopwatch()..start();
    bool valid() => active && id == sequence;
    bool live() => valid() && watch.elapsedMilliseconds < 4000;
    final send = op == 'export';
    final request = OralRequest(
      family: widget.family,
      action: send ? 'preview' : op,
      ref: op == 'invite' ? const Uuid().v4() : c?.ref ?? '',
      recipient: peer,
      revision: c?.revision ?? 0,
      audio: op == 'save' ? audio : '',
      transcript: op == 'save' ? text.text : '',
      solo: op == 'save' && solo,
      selection: op == 'preview' || send
          ? [for (final k in selected) OralChoice(ref: k)]
          : [],
    );
    setState(() {
      busy = true;
      if (op != 'list') {
        note = '';
        preview = [];
        playing = null;
        confirming = null;
      }
    });
    try {
      final data = await repo
          .authenticated((a, t) => a.oralHistory(request, t))
          .timeout(const Duration(seconds: 3));
      if (!valid()) return;
      if (!live()) throw StateError('late');
      if (send) {
        expiry?.cancel();
        expiry = Timer(const Duration(seconds: 4), lock);
        await deliver(data.items, live);
        if (!valid()) return;
        selected.clear();
        note = '请核对接收端副本。已转出的文件无法远程撤回。';
      } else if (op == 'preview') {
        expiry?.cancel();
        expiry = Timer(const Duration(seconds: 6), lock);
        preview = data.items;
      } else if (op == 'play') {
        playing = data.items.single.audio;
      } else {
        if (board == null) note = '';
        board = data;
        final allowed = {
          for (final x in data.items)
            if (!x.mine && x.transfer) x.ref,
        };
        if (!allowed.containsAll(selected)) {
          selected.clear();
          preview = [];
          note = '授权已变化，请重新勾选';
        }
        if (!data.items.any((x) => x.ref == draft && x.pending)) clearDraft();
        if (!data.items.any((x) => x.ref == playRef)) playing = null;
        expiry?.cancel();
        expiry = Timer(const Duration(seconds: 6), lock);
      }
    } catch (_) {
      if (valid()) {
        expiry?.cancel();
        clear();
        note = '暂时无法核对，请检查网络、授权和原声格式后重试';
      }
    } finally {
      if (valid()) {
        setState(() => busy = false);
        refresh = Timer(const Duration(seconds: 2), load);
      }
    }
  }

  String? playRef;
  Widget action(String title, VoidCallback fn) =>
      TextButton(onPressed: busy ? null : fn, child: Text(title));
  Widget tile(OralClip c) => Card(
    key: ValueKey(c.ref),
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('讲述人 ${c.speaker} · 整理人 ${c.editor}'),
          if (c.pending) ...[
            const Text('等待讲述人确认 · 每次邀请仅保存一段'),
            if (!c.mine)
              action('撤销邀请', () => load('cancel', c))
            else ...[
              const Text('确认后整理人可读文字、回放原声。仅提交自己的故事。如含他人声音或信息，请先删去相关部分。'),
              action('选择原声', () => pick(c)),
              const Text('WAV · PCM 16 位 · 16 kHz 单声道 · 最长 30 秒'),
              if (draft == c.ref) ...[
                ContributionPlayer(audio, key: ValueKey(audio.hashCode)),
                TextField(
                  controller: text,
                  maxLength: 800,
                  decoration: const InputDecoration(labelText: '讲述文字'),
                ),
                CheckboxListTile(
                  title: const Text('只有我的讲述，不含其他亲友信息'),
                  value: solo,
                  onChanged: (v) => setState(() => solo = v!),
                ),
                if (solo)
                  action('同意保存这段原声和文字', () {
                    if (text.text.trim().isNotEmpty) {
                      load('save', c);
                    } else {
                      setState(() => note = '请填写讲述文字');
                    }
                  }),
              ],
              action('拒绝', () => load('reject', c)),
            ],
          ] else ...[
            Text(c.recorded.substring(0, 10)),
            Text(c.transcript),
            action('读取原声', () {
              playRef = c.ref;
              load('play', c);
            }),
            if (playing != null && playRef == c.ref)
              ContributionPlayer(playing!, key: ValueKey(c.ref)),
            if (c.mine) ...[
              action(
                c.transfer ? '撤回转交' : '允许整理人转交',
                () => load(c.transfer ? 'deny' : 'allow', c),
              ),
              action(
                c.museum ? '撤回展示' : '允许记忆馆展示',
                () => load(c.museum ? 'hide' : 'museum', c),
              ),
              if (confirming == c.ref) ...[
                const Text('原声和文字将一并删除，无法恢复。'),
                action('确认彻底删除', () => load('delete', c)),
                action('取消', () => setState(() => confirming = null)),
              ] else
                action('删除片段', () => setState(() => confirming = c.ref)),
            ] else if (c.transfer)
              CheckboxListTile(
                title: Text(selected.contains(c.ref) ? '移出选段' : '勾选转交'),
                value: selected.contains(c.ref),
                onChanged: busy
                    ? null
                    : (v) => setState(() {
                        preview = [];
                        if (v!) {
                          selected.add(c.ref);
                        } else {
                          selected.remove(c.ref);
                        }
                      }),
              )
            else
              const Text('仅供整理，未授权转交'),
          ],
        ],
      ),
    ),
  );
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('家庭口述史')),
    body: SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (note.isNotEmpty) Text(note),
          if (board == null)
            action('重新核对', () => load())
          else ...[
            const Text('邀请讲述人', style: TextStyle(fontSize: 20)),
            const Text(
              '邀请即同意以当前昵称署名整理人。保存、转交和记忆馆展示分别授权。转交包含双方署名、日期、原声和文字，已导出的副本无法收回。',
            ),
            for (final p in board!.peers)
              action('邀请 ${p.name}', () => load('invite', null, p.ref)),
            if (board!.items.isEmpty) const Text('暂无口述片段'),
            for (final c in board!.items) tile(c),
            if (selected.isNotEmpty && selected.length <= 5)
              action('导出试读', () => load('preview')),
            if (selected.length > 5) const Text('每次最多选 5 段'),
            if (preview.isNotEmpty) ...[
              const Text('转交清单 · 不含展示许可'),
              for (final x in preview) ...[
                Text(
                  '${x.speaker} 讲述 · ${x.editor} 整理 · ${x.recorded.substring(0, 10)}',
                ),
                Text(x.transcript),
                ContributionPlayer(x.audio, key: ValueKey('preview-${x.ref}')),
              ],
              action('核对授权并导出 ZIP', () => load('export')),
            ],
          ],
        ],
      ),
    ),
  );
}

import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:record/record.dart';
import 'package:video_player/video_player.dart';

import 'scene_store.dart';

class ScenePractice extends StatefulWidget {
  const ScenePractice(this.owner, this.child, this.check, {super.key});
  final String owner, child;
  final Future<bool> Function() check;
  @override
  State<ScenePractice> createState() => _PracticeState();
}

class _PracticeState extends State<ScenePractice> with WidgetsBindingObserver {
  static const prompts = [
    '中文 · 闪卡 · 古诗词\n床前明月光，疑是地上霜。',
    '英语 · 闪卡 · 1 级\nApple. A red apple.',
    '英语 · 买水果 · 2 级\nWhat would you like? Two apples, please.',
    '中文 · 过马路\n小兔要过街，红灯亮了。你会怎么说？',
  ];
  final note = TextEditingController();
  String prompt = prompts.first, mode = '跟读', status = '';
  SceneStore? store;
  List<PracticeItem> items = [];
  AudioRecorder? mic;
  VideoPlayerController? player;
  File? draft;
  bool heard = false;
  Timer? limit;
  bool busy = false;
  bool interrupted = false;
  bool get available => mounted && !interrupted;
  void interrupt() {
    if (interrupted) return;
    interrupted = true;
    limit?.cancel();
    unawaited(cleanup());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) interrupt();
  }

  Future<void>? pending;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    run(load);
  }

  Future<void> load() async {
    final root = await sceneRoot;
    if (!available) return;
    if (root == null) throw StateError('storage');
    store = SceneStore(root, widget.owner, widget.child);
    items = await store!.history();
  }

  void run(Future<void> Function() action) {
    if (busy || !available) return;
    setState(() {
      busy = true;
      status = '';
    });
    pending = perform(action);
  }

  Future<void> perform(Future<void> Function() action) async {
    try {
      await action();
    } catch (_) {
      status = '操作失败，请重试或手记';
    } finally {
      if (available) setState(() => busy = false);
    }
  }

  Future<void> stopPlayer() async {
    final p = player;
    player = null;
    await p?.dispose();
  }

  Future<void> discard() async {
    limit?.cancel();
    try {
      await stopPlayer();
    } finally {
      await releaseDraft();
    }
  }

  Future<void> releaseDraft() async {
    final r = mic;
    mic = null;
    try {
      await r?.cancel();
    } finally {
      try {
        await r?.dispose();
      } finally {
        await removeDraft();
      }
    }
  }

  Future<void> removeDraft() async {
    final f = draft;
    if (f != null && await f.parent.exists()) {
      await f.parent.delete(recursive: true);
    }
    heard = false;
    draft = null;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    interrupt();
    note.dispose();
    super.dispose();
  }

  Future<void> cleanup() async {
    try {
      if (player != null) {
        try {
          await stopPlayer();
        } catch (_) {
          /* Continue with draft cleanup. */
        }
      }
      await pending;
      await discard();
    } catch (_) {
      /* Uncommitted directories are recovered on launch. */
    }
  }

  Future<void> start() async {
    await stopPlayer();
    if (!available || !await widget.check() || !available) return;
    final r = mic = AudioRecorder();
    try {
      if (!await r.hasPermission(request: false)) {
        final allowed = await r.hasPermission();
        await discard();
        status = allowed ? '已允许，请再次点开始录音' : '未允许录音，仍可手记';
        return;
      }
      if (!available) return;
      final f = draft = await store!.draft();
      if (!available) return;
      await r.start(
        const RecordConfig(encoder: AudioEncoder.aacLc),
        path: f.path,
      );
      if (available) {
        limit = Timer(const Duration(seconds: 30), () => run(stop));
      }
    } catch (_) {
      await discard();
      rethrow;
    }
  }

  Future<void> stop() async {
    limit?.cancel();
    try {
      final path = await mic!.stop();
      if (path != draft!.path || await draft!.length() == 0) {
        throw const FormatException();
      }
      await mic!.dispose();
      mic = null;
    } catch (_) {
      await discard();
      rethrow;
    }
  }

  Future<void> play(File file) async {
    await stopPlayer();
    if (!available || !await widget.check() || !available) return;
    final p = player = VideoPlayerController.file(file);
    if (file == draft) {
      heard = false;
      p.addListener(() {
        if (!available || player != p || draft != file) return;
        if (p.value.hasError) {
          setState(() {
            heard = false;
            status = '回放失败，请重试或只记进度';
          });
        } else if (!heard &&
            p.value.isCompleted &&
            p.value.duration > Duration.zero) {
          setState(() => heard = true);
        }
      });
    }
    try {
      await p.initialize().timeout(const Duration(seconds: 5));
      if (available && player == p) await p.play();
    } catch (_) {
      await stopPlayer();
      rethrow;
    }
  }

  Future<void> save(bool keep) async {
    await stopPlayer();
    if (keep && !heard) return;
    if (!available || !await widget.check() || !available) return;
    final label = '${prompt.split('\n').first} · $mode\n${note.text.trim()}';
    if (!keep) await discard();
    if (!available) return;
    await store!.save(label, keep ? draft : null);
    heard = false;
    draft = null;
    if (!available) return;
    note.clear();
    await load();
    status = '已记在本机';
  }

  Widget button(String label, Future<void> Function() action) => OutlinedButton(
    onPressed: busy ? null : () => run(action),
    child: Text(label),
  );
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Text('仅本人本机可见，不上传录音或手记。录音最长 30 秒。'),
      if (status.isNotEmpty) Text(status),
      if (store == null)
        button('重试', load)
      else ...[
        if (draft == null && mic == null) ...[
          for (final p in prompts)
            ListTile(
              selected: p == prompt,
              title: Text(p),
              onTap: busy ? null : () => setState(() => prompt = p),
            ),
          Wrap(
            children: [
              for (final m in ['跟读', '配音', '问答', '孩子原话'])
                ChoiceChip(
                  label: Text(m),
                  selected: m == mode,
                  onSelected: busy ? null : (_) => setState(() => mode = m),
                ),
            ],
          ),
        ] else
          Text('$prompt\n$mode'),
        if (mic == null) ...[
          TextField(
            controller: note,
            enabled: !busy,
            maxLength: 120,
            decoration: const InputDecoration(labelText: '练习手记（可选）'),
          ),
          if (draft == null)
            button('开始录音', start)
          else ...[
            button('回放本次', () => play(draft!)),
            if (heard)
              button('保留录音和进度', () => save(true))
            else
              const Text('完整回放后可保留录音'),
          ],
          button('只记进度', () => save(false)),
        ] else
          button('结束录音', stop),
        button('取消本次', () async {
          await discard();
          if (available) note.clear();
        }),
        if (player != null) button('停止回放', stopPlayer),
        if (mic == null)
          for (final item in items)
            ListTile(
              title: Text(item.label),
              subtitle: item.recorded
                  ? Wrap(
                      children: [
                        button('回放', () => play(store!.audio(item.id))),
                        button('删除录音，保留进度', () async {
                          await stopPlayer();
                          if (!available ||
                              !await widget.check() ||
                              !available) {
                            return;
                          }
                          await store!.removeAudio(item.id);
                          await load();
                        }),
                      ],
                    )
                  : const Text('仅进度'),
            ),
      ],
    ],
  );
}

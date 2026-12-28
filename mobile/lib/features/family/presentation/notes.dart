import 'dart:async';
import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../../../api/client.g.dart';
import '../../../api/transport.dart';
import '../../identity/data/identity_repository.dart';
import '../../family_gift.dart' show ContributionPlayer;

Future<XFile?> Function()? notePicker;

class NotesPage extends StatefulWidget {
  const NotesPage(this.family, this.partner, this.repo, {super.key});
  final String family;
  final Profile partner;
  final IdentityRepository repo;
  @override
  State<NotesPage> createState() => _NotesState();
}

class _NotesState extends State<NotesPage> with WidgetsBindingObserver {
  final draft = TextEditingController();
  final session = IdentityRepository.sessionRevision.value;
  Timer? timer;
  NoteBoard? board;
  NoteEdit? pending;
  String? relation, member, key;
  String reply = '', playing = '', audio = '', message = '';
  bool busy = false, foreground = true;
  int epoch = 0;
  bool get active =>
      mounted &&
      foreground &&
      session == IdentityRepository.sessionRevision.value;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(clear);
    refresh();
  }

  @override
  void dispose() {
    timer?.cancel();
    draft.dispose();
    IdentityRepository.sessionRevision.removeListener(clear);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void clear() {
    timer?.cancel();
    epoch++;
    draft.clear();
    setState(() {
      busy = false;
      pending = null;
      board = null;
      playing = audio = reply = message = '';
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    if (foreground) {
      refresh();
    } else {
      clear();
    }
  }

  NoteEdit edit(
    String action, {
    String? ref,
    String kind = '',
    String value = '',
  }) => NoteEdit(
    family: widget.family,
    member: member!,
    relation: relation!,
    ref: ref ?? const Uuid().v4(),
    action: action,
    kind: kind,
    value: value,
    reply: action == 'send' ? reply : '',
  );

  Future<void> refresh({
    NoteEdit? op,
    bool cancel = false,
    bool poll = false,
  }) async {
    if (!active || busy && !poll) return;
    timer?.cancel();
    final id = ++epoch;
    bool valid() => active && epoch == id;
    setState(() {
      busy = !poll;
      message = '';
      if (!poll) {
        playing = audio = '';
      }
    });
    try {
      final store = key ?? await widget.repo.noteQueueKey(widget.family);
      if (!valid()) return;
      key = store;
      if (cancel || op?.action == 'send') {
        await widget.repo.queueNote(store, cancel ? null : op);
        if (!valid()) return;
        pending = cancel ? null : op;
        draft.clear();
        reply = '';
      }
      final queued = await widget.repo.pendingNote(store);
      if (!valid()) return;
      final next = await widget.repo
          .authenticated((api, token) async {
            if (!valid()) throw StateError('会话变化');
            final home = (await api.localFamilies(token)).items.singleWhere(
              (h) => h.familyId == widget.family,
              orElse: () => throw const ApiFailure('partner_unavailable'),
            );
            final pair = await api.readWedding(
              HouseholdSelection(familyId: widget.family),
              token,
            );
            if (!valid()) throw StateError('会话变化');
            if (pair.partnerId != widget.partner.yangyangId ||
                relation != null && relation != pair.relation ||
                member != null && member != home.member) {
              throw const ApiFailure('partner_unavailable');
            }
            relation = pair.relation;
            member = home.member;
            if (queued != null &&
                (queued.family != widget.family ||
                    queued.relation != relation ||
                    queued.member != member)) {
              await widget.repo.queueNote(store, null);
              throw const ApiFailure('partner_unavailable');
            }
            final watch = Stopwatch()..start();
            final result = await api.coupleNotes(op ?? edit('list'), token);
            if (!valid()) throw StateError('会话变化');
            // Recheck after a delayed response before rendering or starting playback.
            final check =
                op?.action == 'play' || watch.elapsedMilliseconds > 800
                ? await api.coupleNotes(edit('list'), token)
                : result;
            if (!valid()) throw StateError('会话变化');
            if (op?.action == 'play' &&
                check.items.any((x) => x.ref == op!.ref && x.kind == 'voice')) {
              playing = op!.ref;
              audio = result.audio;
            }
            return check;
          })
          .timeout(const Duration(seconds: 6));
      if (!valid()) return;
      if (op?.action == 'send' && queued?.ref == op!.ref) {
        await widget.repo.queueNote(store, null);
        if (!valid()) return;
        pending = null;
      } else {
        pending = queued;
      }
      bool live(String ref) =>
          next.items.any((x) => x.ref == ref && x.kind != 'withdrawn');
      if (!live(playing)) playing = audio = '';
      if (!live(reply)) reply = '';
      setState(() {
        board = next;
        busy = false;
      });
      timer = Timer(const Duration(seconds: 4), () => refresh(poll: true));
    } catch (e) {
      if (!valid()) return;
      clear();
      if (e is ApiFailure &&
          const {
            'partner_unavailable',
            'partnership_unavailable',
            'family_unavailable',
            'session_revoked',
          }.contains(e.code) &&
          key != null) {
        await widget.repo.queueNote(key!, null);
      }
    }
  }

  Future<void> pick() async {
    final current = relation;
    final target = reply;
    try {
      final file =
          await (notePicker?.call() ??
              openFile(
                acceptedTypeGroups: const [
                  XTypeGroup(
                    label: 'WAV',
                    extensions: ['wav'],
                    mimeTypes: ['audio/wav', 'audio/x-wav'],
                    uniformTypeIdentifiers: ['com.microsoft.waveform-audio'],
                  ),
                ],
              ));
      if (file == null) return;
      if (await file.length() > 960044) throw const FormatException();
      final data = await file.readAsBytes();
      if (!active ||
          board == null ||
          relation != current ||
          pending != null ||
          target != reply) {
        return;
      }
      await refresh(
        op: edit('send', kind: 'voice', value: base64Encode(data)),
      );
    } catch (_) {
      if (active) setState(() => message = '请选择 30 秒以内的 WAV 录音');
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = board?.items ?? <NoteItem>[];
    return Scaffold(
      appBar: AppBar(title: const Text('双人留言')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('仅你和伴侣可见 · 解除关系后停止投递'),
            if (busy) const Text('正在核对伴侣权限'),
            if (board == null && !busy) const Text('暂时无法核对权限，联网后刷新查看待发留言'),
            TextButton(
              onPressed: busy ? null : () => refresh(),
              child: const Text('刷新留言'),
            ),
            if (board != null) ...[
              if (pending != null)
                Wrap(
                  children: [
                    TextButton(
                      onPressed: busy ? null : () => refresh(op: pending),
                      child: const Text('重试原留言'),
                    ),
                    TextButton(
                      onPressed: busy ? null : () => refresh(cancel: true),
                      child: const Text('取消重试'),
                    ),
                  ],
                )
              else ...[
                if (reply != '')
                  TextButton(
                    onPressed: () => setState(() => reply = ''),
                    child: const Text('取消回复'),
                  ),
                TextField(
                  controller: draft,
                  maxLength: 300,
                  decoration: const InputDecoration(labelText: '写一张便条'),
                ),
                Wrap(
                  children: [
                    TextButton(
                      onPressed: busy
                          ? null
                          : () {
                              if (draft.text.trim().isNotEmpty) {
                                refresh(
                                  op: edit(
                                    'send',
                                    kind: 'text',
                                    value: draft.text.trim(),
                                  ),
                                );
                              }
                            },
                      child: const Text('发送文字'),
                    ),
                    for (final emoji in ['🌙', '❤️', '🤗', '🕊️'])
                      TextButton(
                        onPressed: busy
                            ? null
                            : () => refresh(
                                op: edit('send', kind: 'emoji', value: emoji),
                              ),
                        child: Text(emoji),
                      ),
                    TextButton(
                      onPressed: busy ? null : pick,
                      child: const Text('选择并发送语音'),
                    ),
                  ],
                ),
                const Text('语音限 30 秒 · WAV 单声道 16 kHz 16 位 PCM'),
                if (message != '') Text(message),
              ],
              for (final n in items.reversed)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(n.mine ? '我' : '伴侣'),
                        if (n.reply != '')
                          Text(
                            items.any(
                                  (x) =>
                                      x.ref == n.reply && x.kind != 'withdrawn',
                                )
                                ? '回复第 ${items.indexWhere((x) => x.ref == n.reply) + 1} 条'
                                : '原留言已撤回',
                          ),
                        if (n.kind == 'withdrawn')
                          const Text('留言已撤回')
                        else ...[
                          if (n.kind == 'voice')
                            TextButton(
                              onPressed: busy
                                  ? null
                                  : () => refresh(op: edit('play', ref: n.ref)),
                              child: const Text('查看语音'),
                            )
                          else
                            Text(n.value),
                          if (playing == n.ref && audio != '')
                            ContributionPlayer(audio, key: ValueKey(n.ref)),
                          Wrap(
                            children: [
                              if (pending == null)
                                TextButton(
                                  onPressed: busy
                                      ? null
                                      : () => setState(() => reply = n.ref),
                                  child: const Text('回复'),
                                ),
                              if (n.mine)
                                TextButton(
                                  onPressed: busy
                                      ? null
                                      : () => refresh(
                                          op: edit('withdraw', ref: n.ref),
                                        ),
                                  child: const Text('撤回留言'),
                                ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

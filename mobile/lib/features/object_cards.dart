import 'dart:typed_data' show BytesBuilder;
import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:record/record.dart';
import 'package:uuid/uuid.dart';

import 'identity/data/identity_repository.dart';
import 'object_book.dart';
import 'soothing.dart' show wave;

class ObjectCards extends StatefulWidget {
  const ObjectCards(this.repo, this.home, {super.key});
  final IdentityRepository repo;
  final String? home;
  @override
  State<ObjectCards> createState() => ObjectCardsState();
}

class ObjectCardsState extends State<ObjectCards> with WidgetsBindingObserver {
  final revision = IdentityRepository.sessionRevision.value,
      scope = IdentityRepository.receiptScope.value;
  final name = TextEditingController(),
      language = TextEditingController(),
      words = TextEditingController(),
      date = TextEditingController(
        text: DateTime.now().toString().split(' ').first,
      );
  static const player = MethodChannel('yangyang/soothing');
  String owner = '', message = '', playing = '';
  String? photo, audio, editing, confirm;
  List<LetterChild> children = [];
  LetterChild? child;
  ObjectBook? book;
  Map<String, dynamic>? retry;
  bool busy = false, locked = false, filter = false, camera = false;
  AudioRecorder? mic;
  Timer? limit, poll;
  late final Timer timer;
  bool get live =>
      mounted &&
      !locked &&
      revision == IdentityRepository.sessionRevision.value &&
      scope == IdentityRepository.receiptScope.value;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(lock);
    IdentityRepository.receiptScope.addListener(lock);
    timer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (book != null && !camera) load(check: true);
    });
    load();
  }

  void stop() {
    poll?.cancel();
    if (playing.isNotEmpty) {
      unawaited(player.invokeMethod<int>('stop', {'id': playing}));
    }
    playing = '';
  }

  void lock() {
    if (!mounted || locked) return;
    clear();
    setState(() => locked = true);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && playing.isNotEmpty) {
      setState(() {
        stop();
        message = '已停止';
      });
    }
    if (!camera && state == AppLifecycleState.paused) lock();
  }

  bool get hasCard =>
      editing != null ||
      photo != null ||
      audio != null ||
      name.text.isNotEmpty ||
      language.text.isNotEmpty;
  void discardCard() {
    photo = audio = editing = null;
    name.clear();
    language.clear();
  }

  void abortRecording() {
    final old = mic;
    mic = null;
    limit?.cancel();
    if (old != null) unawaited(release(old));
  }

  Future<void> release(AudioRecorder old) async {
    try {
      await old.stop();
    } catch (_) {
      /* May still be requesting permission. */
    } finally {
      await old.dispose();
    }
  }

  void clear() {
    stop();
    abortRecording();
    discardCard();
    confirm = null;
    words.clear();
    retry = null;
    filter = false;
  }

  @override
  void dispose() {
    timer.cancel();
    clear();
    for (final c in [name, language, words, date]) {
      c.dispose();
    }
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(lock);
    IdentityRepository.receiptScope.removeListener(lock);
    super.dispose();
  }

  Future<bool> load({
    LetterChild? target,
    Map<String, dynamic>? change,
    bool check = false,
  }) async {
    if (!live || busy) return false;
    if (target != null && (hasCard || words.text.isNotEmpty)) {
      setState(() => message = '请先保存或放弃未保存内容，再换孩子');
      return false;
    }
    if (!check) stop();
    setState(() {
      busy = true;
      if (!check) message = '';
      if (target != null) {
        clear();
        book = null;
        child = target;
      }
    });
    try {
      if (owner.isEmpty) owner = await widget.repo.diaryOwner() ?? '';
      final list = (await widget.repo.letterChildren(owner, revision))
          .where(
            (c) =>
                widget.home == null || c.target.startsWith('${widget.home}/'),
          )
          .toList();
      if (!live) return false;
      if (child != null && !list.contains(child)) {
        clear();
        book = null;
        children = [];
        child = null;
        message = '家庭授权有变化，请重新核对';
        return false;
      }
      children = list;
      if (list.isEmpty) {
        message = '暂无可代管的儿童档案';
        return false;
      }
      child ??= list.first;
      final result = await widget.repo.objectBook(
        owner,
        revision,
        child!,
        () => live,
        change: change,
      );
      if (!live) return false;
      book = result;
      if (change != null) {
        retry = null;
        confirm = null;
        filter = false;
        if (change['kind'] == 'said') words.clear();
        if (['edit', 'card'].contains(change['kind']) ||
            (change['kind'] == 'delete' && editing == change['id'])) {
          discardCard();
        }
        message = '已保存';
      }
      return true;
    } catch (_) {
      if (live) {
        stop();
        abortRecording();
        book = null;
        children = [];
        retry = change ?? retry;
        message = '暂时无法核对授权或保存，请重试';
      }
      return false;
    } finally {
      if (live) setState(() => busy = false);
    }
  }

  Future<void> capture() async {
    stop();
    setState(() => camera = true);
    String? result;
    try {
      final raw = await const MethodChannel('yangyang/reminders')
          .invokeMethod<Uint8List>('artworkCamera');
      if (raw != null) {
        final codec = await ui.instantiateImageCodec(
          raw,
          targetWidth: 640,
          allowUpscaling: false,
        );
        final frame = await codec.getNextFrame();
        codec.dispose();
        final bytes = await frame.image.toByteData(
          format: ui.ImageByteFormat.png,
        );
        frame.image.dispose();
        if (bytes != null && bytes.lengthInBytes <= 2097152) {
          result = base64Encode(bytes.buffer.asUint8List());
        }
      }
    } catch (_) {
      result = null;
    }
    if (!live) return;
    camera = false;
    if (await load() && live) {
      setState(() {
        if (result != null) photo = result;
        message = result == null ? '拍照不可用或图片过大，可用文字' : '照片已就绪';
      });
    }
  }

  Future<void> record() async {
    stop();
    final current = AudioRecorder();
    setState(() => mic = current);
    try {
      if (!await current.hasPermission()) throw StateError('permission');
      if (mic != current) return;
      final stream = await current.startStream(
        const RecordConfig(
          encoder: AudioEncoder.pcm16bits,
          sampleRate: 22050,
          numChannels: 1,
        ),
      );
      if (mic != current) return;
      limit = Timer(const Duration(seconds: 8), finish);
      final data = BytesBuilder();
      await for (final chunk in stream.timeout(const Duration(seconds: 10))) {
        if (mic != current) return;
        if (data.length + chunk.length <= 44100 * 8) data.add(chunk);
      }
      if (mic != current) return;
      if (data.length < 4410) throw StateError('short');
      audio = base64Encode(wave(data.takeBytes()).buffer.asUint8List());
      message = '录音已就绪';
    } catch (_) {
      if (current == mic) message = '录音不可用，可用文字';
    } finally {
      if (mic == current) {
        limit?.cancel();
        mic = null;
        await current.dispose();
        if (live) setState(() {});
      }
    }
  }

  Future<void> finish() async {
    try {
      await mic?.stop();
    } catch (_) {
      lock();
    }
  }

  Future<void> play(String data) async {
    if (!await load() || !live) return;
    final id = const Uuid().v4();
    setState(() {
      playing = id;
      message = '正在播放示范';
    });
    try {
      if (await player.invokeMethod<int>('play', {
            'id': id,
            'once': true,
            'seconds': 12,
            'tracks': [base64Decode(data)],
          }) !=
          1) {
        throw StateError('audio');
      }
      if (playing != id) return;
      poll = Timer.periodic(const Duration(milliseconds: 200), (t) async {
        final attached = await player.invokeMethod<bool>('attached', {
          'id': id,
        });
        if (live && playing == id && attached != true) {
          setState(() {
            stop();
            message = '播放已结束';
          });
        }
      });
    } catch (_) {
      if (live && playing == id) {
        setState(() {
          stop();
          message = '暂时无法播放';
        });
      }
    }
  }

  void save(String kind, [String? id, String? event]) {
    final card = kind == 'card' || kind == 'edit';
    final text = card
        ? name.text
        : kind == 'said'
        ? words.text
        : '';
    final value = date.text;
    if ((['card', 'said', 'heard'].contains(kind) &&
            !ObjectBook.validDate(value)) ||
        ((card || kind == 'said') && text.trim().isEmpty)) {
      setState(() => message = '请核对日期、物品名称或原话');
      return;
    }
    load(
      change: {
        'kind': kind,
        'id': id ?? const Uuid().v4(),
        'op': const Uuid().v4(),
        'text': text,
        'date': value,
        if (card) ...{
          'photo': photo,
          'audio': audio,
          'language': language.text,
        },
        'event': ?event,
      },
    );
  }

  Widget button(String label, VoidCallback fn) => TextButton(
    onPressed: busy || camera || mic != null ? null : fn,
    child: Text(label),
  );
  Widget field(String label, TextEditingController controller) => TextField(
    controller: controller,
    readOnly: busy || camera,
    maxLength: controller == words ? 300 : 40,
    decoration: InputDecoration(labelText: label),
    onChanged: (_) {
      if (filter) setState(() {});
    },
  );
  Widget picture(String data) => Image.memory(
    base64Decode(data),
    height: 150,
    errorBuilder: (_, _, _) => const Text('图片无法显示'),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('实物认知卡')),
    body: !live
        ? const Center(child: Text('请返回重新进入'))
        : SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('仅本人本机可见，不自动发布。每张卡可录一种说法，多种语言可分别制卡。'),
                if (message.isNotEmpty) Text(message),
                if (book == null)
                  button(
                    retry == null ? '重新核对' : '核对并重试',
                    () => load(change: retry),
                  ),
                if (book != null) ...[
                  for (final c in children)
                    ChoiceChip(
                      label: Text(c.label),
                      selected: child == c,
                      onSelected: busy || mic != null || camera
                          ? null
                          : (_) => load(target: c),
                    ),
                  button(
                    '放弃未保存内容',
                    () => setState(() {
                      clear();
                      message = '已放弃未保存内容';
                    }),
                  ),
                  field('日期 YYYY-MM-DD', date),
                  button(
                    filter ? '显示全部日期' : '只看这一天',
                    () => setState(() => filter = !filter),
                  ),
                  field('物品名称', name),
                  field('方言或语言', language),
                  if (photo != null) picture(photo!),
                  Wrap(
                    children: [
                      button('拍照', capture),
                      if (photo != null)
                        button('移除照片', () => setState(() => photo = null)),
                      if (mic == null)
                        button('录示范（最多 8 秒）', record)
                      else
                        TextButton(
                          onPressed: finish,
                          child: const Text('结束录音'),
                        ),
                      if (audio != null)
                        button('移除录音', () => setState(() => audio = null)),
                      button(
                        editing == null ? '制作卡片' : '保存修改',
                        () => save(editing == null ? 'card' : 'edit', editing),
                      ),
                      if (editing != null)
                        button('取消编辑', () => setState(discardCard)),
                    ],
                  ),
                  field('孩子原话（自己说出时填写）', words),
                  const Text('播放不会记入观察。请按实际情况确认。'),
                  if (playing.isNotEmpty)
                    button(
                      '停止播放',
                      () => setState(() {
                        stop();
                        message = '已停止';
                      }),
                    ),
                  if (book!.rows.isEmpty) const Text('暂无卡片'),
                  for (final row in book!.rows.reversed)
                    if (!filter ||
                        row['date'] == date.text ||
                        row['events'].any((e) => e['date'] == date.text))
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            children: [
                              Text("${row['text']} · ${row['language']}"),
                              Text("制卡 ${row['date']} · ${row['author']}"),
                              if (row['photo'] != null) picture(row['photo']),
                              Wrap(
                                children: [
                                  if (row['audio'] != null)
                                    button('播放示范', () => play(row['audio'])),
                                  button(
                                    '确认听过示范',
                                    () => save('heard', row['id']),
                                  ),
                                  button(
                                    '确认自己说出',
                                    () => save('said', row['id']),
                                  ),
                                  button(
                                    '编辑卡片',
                                    () => setState(() {
                                      stop();
                                      if (hasCard) {
                                        message = '请先保存或放弃未保存内容，再编辑卡片';
                                        return;
                                      }
                                      confirm = null;
                                      editing = row['id'];
                                      name.text = row['text'];
                                      language.text = row['language'];
                                      photo = row['photo'];
                                      audio = row['audio'];
                                    }),
                                  ),
                                  if (confirm == row['id']) ...[
                                    button(
                                      '确认删除卡片和全部观察',
                                      () => save('delete', row['id']),
                                    ),
                                    button(
                                      '取消删除',
                                      () => setState(() => confirm = null),
                                    ),
                                  ] else
                                    button(
                                      '删除卡片',
                                      () => setState(() {
                                        stop();
                                        if (editing == row['id']) {
                                          message = '请先保存或取消编辑';
                                          return;
                                        }
                                        confirm = row['id'];
                                      }),
                                    ),
                                ],
                              ),
                              for (final e in row['events'].reversed)
                                if (!filter || e['date'] == date.text) ...[
                                  Text(
                                    "${e['date']} · ${e['author']} · ${e['object']} · ${e['language']}",
                                  ),
                                  Text(
                                    e['kind'] == 'heard'
                                        ? '听过示范'
                                        : '自己说出「${e['text']}」',
                                  ),
                                  button(
                                    '删除这次观察',
                                    () => save('remove', row['id'], e['op']),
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

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'chat_service.dart';
import 'diary_store.dart';
import 'identity/data/identity_repository.dart';

const baseTasks = {
  '买纸巾',
  '买牛奶',
  '买面包',
  '取快递',
  '洗衣服',
  '收衣服',
  '打扫房间',
  '倒垃圾',
  '浇花',
  '整理书桌',
  '还书',
  '洗碗',
};
const times = [
  '',
  '今天',
  '明天',
  '后天',
  '早上',
  '上午',
  '中午',
  '下午',
  '晚上',
  '今晚',
  '明早',
  '明晚',
];
final adultTasks = Set<String>.unmodifiable({
  for (final time in times)
    for (final task in baseTasks) '$time$task',
});
List<String> splitNotes(String text) => text
    .split(RegExp(r'[，,。；;、\n]+|然后|接着'))
    .map((e) => e.trim())
    .where((e) => e.isNotEmpty)
    .toSet()
    .toList();

List<String>? voiceLabels(String answer, int count) {
  try {
    final data = jsonDecode(answer);
    if (data is List &&
        data.length == count &&
        data.every((v) => const ['家务', '采购', '其他'].contains(v))) {
      return data.cast<String>();
    }
  } on FormatException {
    return null;
  }
  return null;
}

class VoiceNotes extends ConsumerStatefulWidget {
  const VoiceNotes(this.repo, this.owner, {super.key, this.draftTitle});
  final String? draftTitle;
  final IdentityRepository repo;
  final String owner;
  @override
  ConsumerState<VoiceNotes> createState() => _VoiceNotesState();
}

class _VoiceNotesState extends ConsumerState<VoiceNotes>
    with WidgetsBindingObserver {
  final input = TextEditingController();
  final outbound = <int>{};
  static const channel = MethodChannel('yangyang/voice');
  bool listening = false;
  final rows = <String>[];
  final labels = <int, String>{};
  final dismissed = <int>{};

  late final ChatConnection chat;
  final signals = Listenable.merge([
    IdentityRepository.sessionRevision,
    IdentityRepository.receiptScope,
  ]);
  final revision = IdentityRepository.sessionRevision.value;
  final scope = IdentityRepository.receiptScope.value;
  bool get active =>
      mounted &&
      scope == IdentityRepository.receiptScope.value &&
      revision == IdentityRepository.sessionRevision.value;
  bool busy = false, saving = false;
  int generation = 0;
  String message = '';
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    signals.addListener(reset);
    chat =
        ChatConnection(widget.repo, widget.owner, ref.read(chatClientFactory))
          ..foreground = (() =>
              active &&
              WidgetsBinding.instance.lifecycleState ==
                  AppLifecycleState.resumed)
          ..confirmBudget = (notice) async =>
              active && await confirm('月度预算提醒', notice, '继续发送');
  }

  Future<void> stop() async {
    try {
      await channel.invokeMethod<void>('cancel');
    } on Exception {
      return;
    }
  }

  void reset() {
    generation++;
    unawaited(stop());
    chat.close();
    input.clear();
    setState(clear);
  }

  void clear() {
    outbound.clear();
    rows.clear();
    dismissed.clear();
    labels.clear();
    message = '';
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && (busy || listening)) cancel();
  }

  @override
  void dispose() {
    unawaited(stop());
    WidgetsBinding.instance.removeObserver(this);
    signals.removeListener(reset);
    chat.close();
    input.dispose();
    super.dispose();
  }

  void cancel() {
    generation++;
    if (listening) unawaited(stop());
    chat.cancel();
    setState(() {
      message = listening ? '已停止，可手动填写。' : '已取消。已发请求可能计费。';
      busy = listening = false;
    });
  }

  Future<void> listen() async {
    final id = ++generation;
    setState(() {
      listening = true;
      message = '准备本机识别，请按系统提示授权。';
    });
    try {
      final result = await channel
          .invokeMethod<String>('listen')
          .timeout(const Duration(seconds: 30));
      if (!active || generation != id) return;
      if (result == null || result.trim().isEmpty || result.length > 600) {
        throw const FormatException();
      }
      clear();
      input.text = result;
      message = '请先校对，可直接修改。';
    } catch (_) {
      if (active && generation == id) message = '未获权限、设备不支持或识别失败。可手动填写。';
    } finally {
      if (active && generation == id) {
        unawaited(stop());
        setState(() => listening = false);
      }
    }
  }

  Future<bool> confirm(String title, String body, String button) async {
    final id = generation;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => ListenableBuilder(
        listenable: signals,
        builder: (_, child) => AlertDialog(
          scrollable: true,
          title: Text(title),
          content: Text(active && id == generation ? body : '已失效，请重新核对'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('取消'),
            ),
            if (active && id == generation)
              FilledButton(
                onPressed: () => Navigator.pop(c, true),
                child: Text(button),
              ),
          ],
        ),
      ),
    );
    return active && id == generation && ok == true;
  }

  void prepare() {
    final parts = splitNotes(input.text);
    setState(() {
      clear();
      if (parts.isEmpty ||
          parts.length > 12 ||
          parts.any((e) => todoTitle(e) == null)) {
        message = '请填写 1 至 12 项，每项最多 120 字。';
        return;
      }
      rows.addAll(parts);
      message = '已合并相同事项。只勾选本人成人通用事项，儿童、健康及其他内容留在本机。';
    });
  }

  Future<void> preview() async {
    final indices = outbound.toList()..sort();
    if (indices.isEmpty ||
        indices.any(
          (i) => dismissed.contains(i) || !adultTasks.contains(rows[i]),
        )) {
      return;
    }
    final prompt = [
      '依次归类为家务、采购或其他，仅返回等长的 JSON 字符串数组。',
      for (final i in indices) rows[i],
    ].join('\n');
    final id = ++generation;
    bool valid() => active && id == generation;
    setState(() {
      busy = true;
      labels.clear();
      outbound.clear();
    });
    try {
      final choice = await chat.load();
      if (!valid()) return;
      if (choice == null || !choice.enabled) throw const ChatIssue('未启用模型。');
      if (!await confirm(
        '本次外发预览',
        '硅基流动 · ${choice.model}\n确认仅含本人成人通用事项，可能计费。发送正文如下\n\n$prompt',
        '确认授权并发送',
      )) {
        return;
      }
      final answer = await chat.send(choice.model, prompt, voice: true);
      if (!valid()) return;
      final result = voiceLabels(answer, indices.length);
      if (result == null) throw const ChatIssue('归类无效。');
      for (final (n, i) in indices.indexed) {
        labels[i] = result[n];
      }
      message = '分类仅供核对，保存时使用原文。';
    } catch (e) {
      if (valid()) message = '${e is ChatIssue ? e.message : "整理失败。"} 仍可手动核对。';
    } finally {
      if (valid()) setState(() => busy = false);
    }
  }

  Future<void> save(int i) async {
    final title = rows[i];
    setState(() => saving = true);
    try {
      if (!await confirm('本人本机待办', '$title\n仅建立待办，不登记用药事实，不通知他人。', '确认建立这一项')) {
        return;
      }
      await saveVoiceTodo(
        widget.owner,
        title,
        () async =>
            active && await widget.repo.diaryOwner() == widget.owner && active,
      );
      if (active) {
        dismissed.add(i);
        outbound.remove(i);
        message = '已建立一项本人待办。';
      }
    } catch (_) {
      if (active) message = '可能已有相同待办，请核对账号和待办列表。';
    } finally {
      if (active) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final idle = !busy && !listening && !saving;
    final prefix = widget.draftTitle?.trim() ?? '';
    final note = input.text.trim();
    final draft = note.isEmpty
        ? null
        : todoTitle(prefix.isEmpty ? note : '$prefix，$note');
    return Scaffold(
      appBar: AppBar(title: Text(widget.draftTitle == null ? '语音记小事' : '语音输入')),
      body: !active
          ? const Text('账号或家庭已变化')
          : SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text('仅在本机转写普通话，不保存或上传原声。首次授权后如被中断请再点一次。说完停顿即可结束。'),
                  if (idle)
                    OutlinedButton(
                      onPressed: listen,
                      child: const Text('开始本机转写（替换文字）'),
                    ),
                  TextField(
                    controller: input,
                    enabled: idle,
                    autocorrect: false,
                    enableSuggestions: false,
                    enableIMEPersonalizedLearning: false,
                    maxLength: 600,
                    minLines: 2,
                    maxLines: 6,
                    decoration: const InputDecoration(hintText: '买纸巾，然后取快递'),
                    onChanged: (_) => setState(clear),
                  ),
                  if (idle && widget.draftTitle != null) ...[
                    if (note.isNotEmpty && draft == null)
                      const Text('待办限一行，合计不超过 120 字。'),
                    FilledButton(
                      onPressed: draft == null
                          ? null
                          : () => Navigator.pop(context, draft),
                      child: Text(prefix.isEmpty ? '填入待办' : '追加到待办'),
                    ),
                    TextButton(
                      onPressed: prepare,
                      child: const Text('拆成多条本机待办'),
                    ),
                  ] else if (idle)
                    FilledButton(
                      onPressed: prepare,
                      child: const Text('本机拆分并核对'),
                    ),
                  if (listening || busy)
                    TextButton(
                      onPressed: cancel,
                      child: Text(listening ? '取消收音' : '取消整理'),
                    ),
                  Text(message),
                  for (final (i, title) in rows.indexed)
                    if (!dismissed.contains(i))
                      Card(
                        child: Column(
                          children: [
                            CheckboxListTile(
                              title: Text(title),
                              subtitle: Text(
                                labels[i] ??
                                    (adultTasks.contains(title)
                                        ? '允许勾选外发'
                                        : '仅本机'),
                              ),
                              value: outbound.contains(i),
                              onChanged: idle && adultTasks.contains(title)
                                  ? (v) => setState(() {
                                      if (v == true) {
                                        outbound.add(i);
                                      } else {
                                        outbound.remove(i);
                                      }
                                    })
                                  : null,
                            ),
                            Wrap(
                              children: [
                                TextButton(
                                  onPressed: idle
                                      ? () => setState(() {
                                          dismissed.add(i);
                                          outbound.remove(i);
                                        })
                                      : null,
                                  child: const Text('放弃此项'),
                                ),
                                TextButton(
                                  onPressed: idle ? () => save(i) : null,
                                  child: const Text('核对待办'),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                  if (outbound.isNotEmpty && idle)
                    FilledButton(
                      onPressed: preview,
                      child: const Text('核对外发正文'),
                    ),
                  ExpansionTile(
                    title: const Text('可外发的完整短句'),
                    children: [
                      Text(
                        '可在句首加一个时间词（${times.skip(1).join('、')}）。只保留文字，不设提醒。\n${baseTasks.join('、')}',
                      ),
                    ],
                  ),
                ],
              ),
            ),
    );
  }
}

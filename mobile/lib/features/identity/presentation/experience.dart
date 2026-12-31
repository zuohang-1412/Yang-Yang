import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

import '../../../api/client.g.dart';
import '../data/identity_repository.dart';
import 'profile_avatar.dart';
import '../../experience_recovery.dart';

@visibleForTesting
void Function(String)? afterExperienceWrite;
@visibleForTesting
Future<XFile?> Function()? practicePicker;

class ExperiencePage extends StatefulWidget {
  const ExperiencePage(
    this.owner,
    this.repo, {
    super.key,
    this.feed = false,
    this.topics = false,
  });
  final bool topics, feed;
  final String owner;
  final IdentityRepository repo;
  @override
  State<ExperiencePage> createState() => _ExperienceState();
}

class _ExperienceState extends State<ExperiencePage>
    with WidgetsBindingObserver {
  final revision = IdentityRepository.sessionRevision.value;
  final query = TextEditingController(),
      comment = TextEditingController(),
      question = TextEditingController(),
      practice = TextEditingController();
  final replies = <String, TextEditingController>{};
  void resetInputs() {
    comment.clear();
    question.clear();
    practice.clear();
    for (final c in replies.values) {
      c.clear();
    }
  }

  bool ready = false;
  int epoch = 0, generation = 0;
  String topic = '', media = '', submitted = '';
  static const categories = [
    '恋爱婚姻',
    '备孕孕期',
    '育儿',
    '好物',
    '家庭生活',
    '美食营养',
    '运动健身',
    '成长教育',
    '父母养老',
    '人生故事',
  ];

  Future<bool> current(ExperienceView v, int id) async {
    final check = await send(const ExperienceRequest(action: '核对'));
    if (!active ||
        id != epoch ||
        check.version != v.version ||
        check.revision != v.revision) {
      return false;
    }
    if (generation != check.generation) {
      generation = check.generation;
      query.clear();
      submitted = '';
    }
    // Details contain no history. A clear elsewhere must not discard private edits.
    return item.isNotEmpty || check.generation == v.generation;
  }

  bool busy = false;
  String item = '', photo = '';
  ExperienceView? view;
  ExperienceRequest? retry;
  late final Timer timer;
  bool get active =>
      mounted && revision == IdentityRepository.sessionRevision.value;

  @override
  void initState() {
    super.initState();
    IdentityRepository.sessionRevision.addListener(clear);
    WidgetsBinding.instance.addObserver(this);
    timer = Timer.periodic(const Duration(seconds: 4), (_) => verify());
    load(widget.feed ? '推荐' : '检索');
  }

  @override
  void dispose() {
    timer.cancel();
    IdentityRepository.sessionRevision.removeListener(clear);
    WidgetsBinding.instance.removeObserver(this);
    query.dispose();
    comment.dispose();
    question.dispose();
    practice.dispose();
    for (final c in replies.values) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) clear();
  }

  void clear() {
    epoch++;
    resetInputs();
    query.clear();
    submitted = '';
    setState(() {
      busy = false;
      view = null;
      retry = null;
      photo = '';
      item = '';
    });
  }

  Future<ExperienceView> send(ExperienceRequest request) => widget.repo
      .authenticatedOwner(widget.owner, (api, t) => api.discussion(request, t));
  Future<void> verify() async {
    final previous = view;
    final id = epoch;
    if (previous == null || !active) return;
    try {
      if (await current(previous, id)) return;
    } catch (_) {}
    if (active && id == epoch) clear();
  }

  Future<void> load(
    String action, {
    String? target,
    String thread = '',
    ExperienceRequest? again,
  }) async {
    if (!active || busy) return;
    final previousItem = item;
    final preference = view?.revision ?? 0;
    if ([
      '推荐',
      '开启个性化',
      '关闭个性化',
      '减少同类',
      '恢复同类',
      '同意统计',
      '拒绝统计',
      '撤回统计',
      '屏蔽作者',
    ].contains(action)) {
      target = '';
    }
    if (action == '搜索') submitted = query.text.trim();
    if (['检索', '搜索', '清除记录', '我的收藏'].contains(action)) {
      target = '';
    }
    if (target != null && target != item) {
      resetInputs();
      photo = '';
      item = target;
    }
    final message = switch (action) {
      '评论' => comment,
      '追评' => practice,
      '回复' => replies[thread]!,
      _ => question,
    };
    final writing = ['提问', '追评', '回复', '评论'].contains(action);
    if (writing && message.text.trim().isEmpty && again == null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('请先填写文字')));
      return;
    }
    final req =
        again ??
        ExperienceRequest(
          action: action,
          revision: preference,
          item: ['减少同类', '恢复同类', '屏蔽作者'].contains(action) ? previousItem : item,
          query: ['搜索', '检索'].contains(action) ? submitted : '',
          topic: topic,
          media: media,
          generation: generation,
          thread: thread,
          message: writing ? message.text : '',
          picture: action == '追评' ? photo : '',
        );
    final id = ++epoch;
    setState(() {
      busy = true;
      view = null;
      retry = null;
    });
    ExperienceView? result;
    try {
      var request = req;
      if (action == '推荐' && view == null) {
        final snapshot = await send(const ExperienceRequest(action: '核对'));
        if (!active || id != epoch) return;
        request = ExperienceRequest(action: '推荐', revision: snapshot.revision);
      }
      var response = await send(request);
      if (!active || id != epoch) return;
      if (action == '屏蔽作者') {
        response = await send(const ExperienceRequest(action: '检索'));
      }
      if (item.isNotEmpty && action != '详情') {
        afterExperienceWrite?.call(action);
        response = await send(ExperienceRequest(action: '详情', item: item));
      }
      if (!active || id != epoch) return;
      if (await current(response, id)) result = response;
    } catch (_) {}
    if (!active || id != epoch) return;
    if (writing) message.clear();
    if (result == null) resetInputs();
    if (action == "追评" || result == null) {
      photo = '';
    }
    setState(() {
      busy = false;
      view = result;
      if (result != null) {
        ready = true;

        if (action == '清除记录' && result.history.isNotEmpty) {
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: Text('记录已变化，请核对后再次清除')));
        }
      } else {
        retry = action == '搜索'
            ? ExperienceRequest(
                action: '检索',
                topic: topic,
                media: media,
                query: submitted,
              )
            : req;
      }
    });
  }

  Future<void> attach() async {
    final key = item;
    try {
      final file = practicePicker != null
          ? await practicePicker!()
          : await openFile(
              acceptedTypeGroups: [
                const XTypeGroup(
                  label: '成品照片',
                  extensions: ['png', 'jpg', 'jpeg'],
                  uniformTypeIdentifiers: ['public.png', 'public.jpeg'],
                ),
              ],
            );
      if (file == null || !active) return;
      final data = base64Encode(await readAvatar(file));
      if (!active || busy || item.isNotEmpty && item != key) return;
      await load('详情', target: key);
      if (active && item == key && view != null) setState(() => photo = data);
    } catch (_) {
      if (mounted && active) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('请选择有效的虚构成品照片')));
      }
    }
  }

  Widget button(String title, VoidCallback run) => OutlinedButton(
    onPressed: busy || !active ? null : run,
    child: Text(title),
  );
  Widget picture(String data) =>
      KeyedSubtree(child: _Picture(data, key: ValueKey((epoch, data))));
  @override
  Widget build(BuildContext context) {
    final v = view;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.feed
              ? '互动与个性化推荐'
              : widget.topics
              ? '按话题查经验'
              : '经验收藏与讨论',
        ),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('封闭演练 · 仅用虚构内容。私问只给双方看，追评仅存本人受限稿，不对外发布。'),
            TextField(
              controller: query,
              maxLength: 80,
              decoration: InputDecoration(
                labelText: '话题、内容或来源',
                suffixIcon: item.isNotEmpty
                    ? null
                    : IconButton(
                        tooltip: '取消搜索',
                        icon: const Icon(Icons.close),
                        onPressed: !active
                            ? null
                            : () {
                                query.clear();
                                if (busy ||
                                    submitted.isNotEmpty ||
                                    retry != null) {
                                  clear();
                                  load('检索');
                                }
                              },
                      ),
              ),
              onSubmitted: (_) => load('搜索'),
            ),
            Wrap(
              spacing: 8,
              children: [
                button('检索', () => load('搜索')),
                button('我的收藏', () => load('我的收藏')),
                if (item.isEmpty)
                  OutlinedButton(
                    onPressed: !active || !ready
                        ? null
                        : () {
                            clear();
                            load('清除记录');
                          },
                    child: const Text('清除记录'),
                  ),
                if (item.isNotEmpty) button('重新核对', () => load('详情')),
              ],
            ),
            if (widget.feed) ...[
              button('查看推荐', () => load('推荐')),
              if (v != null && item.isEmpty) ...[
                const Text('仅按社区点赞、收藏、关注排序，不读取家庭搜索、相册或私人记忆。关注不授予家庭权限。'),
                Text(v.personalized ? '个性化已开启' : '非个性化 · 按内容编号'),
                Wrap(
                  children: [
                    for (final a in [
                      v.personalized ? '关闭个性化' : '开启个性化',
                      if (!v.statistics) '拒绝统计',
                      v.statistics ? '撤回统计' : '同意统计',
                    ])
                      button(a, () => load(a)),
                  ],
                ),
                Text(
                  '可选统计仅计主动查看推荐次数，撤回即清零。当前${v.statistics ? "已同意" : "未开启"} · ${v.opens} 次',
                ),
              ],
            ],
            if (item.isEmpty && widget.topics) ...[
              Wrap(
                spacing: 6,
                children: [
                  for (final name in ['全部话题', ...categories])
                    ChoiceChip(
                      label: Text(name),
                      selected: topic == name || topic == '' && name == '全部话题',
                      onSelected: busy || !active
                          ? null
                          : (_) {
                              topic = name == '全部话题' ? '' : name;
                              load('检索');
                            },
                    ),
                ],
              ),
              Wrap(
                spacing: 6,
                children: [
                  for (final name in ['全部形式', '图文', '视频'])
                    ChoiceChip(
                      label: Text(name),
                      selected: media == name || media == '' && name == '全部形式',
                      onSelected: busy || !active
                          ? null
                          : (_) {
                              media = name == '全部形式' ? '' : name;
                              load('检索');
                            },
                    ),
                ],
              ),
            ],
            if (item.isEmpty && v != null && v.history.isNotEmpty)
              Wrap(
                spacing: 6,
                children: [
                  const Text('本人社区搜索'),
                  for (final h in v.history)
                    ActionChip(
                      label: Text(h.term),
                      onPressed: () {
                        query.text = h.term;
                        load('搜索');
                      },
                    ),
                ],
              ),
            if (busy)
              const LinearProgressIndicator()
            else if (v == null) ...[
              const Text('暂不可用或结果未确认，请重新核对。'),
              if (retry case final r?)
                button('重试', () => load(r.action, again: r)),
            ] else if (item.isEmpty) ...[
              if (v.invalid > 0) Text('已失效 · ${v.invalid} 条'),
              if (v.posts.isEmpty) const Text('暂无可查看的经验'),
              if (v.posts.where((e) => e.model.isNotEmpty).length >= 2) ...[
                const Text('商品对比 · 型号 / 规格'),
                for (final e in v.posts.where((e) => e.model.isNotEmpty))
                  Text('${e.content} · ${e.model} / ${e.spec}'),
              ],
              for (final e in v.posts)
                ListTile(
                  title: Text(e.content),
                  subtitle: Text('${e.topic} · ${e.kind}\n来源 · ${e.source}'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => load('详情', target: e.key),
                ),
            ] else ...[
              const Divider(),
              Text(
                v.posts.single.content,
                style: Theme.of(context).textTheme.titleLarge,
              ),
              if (v.posts.single.model.isNotEmpty)
                Text('型号 ${v.posts.single.model} · 规格 ${v.posts.single.spec}'),
              Text('来源 · ${v.posts.single.source}'),
              if (widget.feed) ...[
                Text('喜欢 · ${v.likes}'),
                Wrap(
                  children: [
                    for (final a in [
                      v.liked ? '取消点赞' : '点赞',
                      if (!v.author) v.following ? '取消关注' : '关注',
                      if (v.personalized) v.reduced ? '恢复同类' : '减少同类',
                      if (!v.author) '屏蔽作者',
                    ])
                      button(a, () => load(a)),
                  ],
                ),
                for (final c in v.comments) Text('社区评论 · ${c.text}'),
                TextField(
                  controller: comment,
                  maxLength: 500,
                  decoration: const InputDecoration(
                    labelText: '封闭组可见评论 · 仅虚构文字',
                  ),
                ),
                button('提交评论', () => load('评论')),
              ],
              if (v.picture.isNotEmpty) picture(v.picture),
              if (v.clip.isNotEmpty) _Clip(v.clip, key: ValueKey(epoch)),
              button(
                v.saved ? '取消收藏' : '收藏',
                () => load(v.saved ? '取消' : '收藏'),
              ),
              const Divider(),
              const Text('私密问答 · 每条提问单独回复'),
              for (final t in v.threads) ...[
                Text(t.question),
                if (t.answer.isNotEmpty)
                  Text(t.answer)
                else if (v.author) ...[
                  TextField(
                    key: ValueKey(t.key),
                    controller: replies.putIfAbsent(
                      t.key,
                      TextEditingController.new,
                    ),
                    maxLength: 500,
                    decoration: InputDecoration(
                      labelText: '仅回复「${t.question}」的提问者',
                    ),
                  ),
                  Wrap(
                    spacing: 8,
                    children: [
                      button('回复此问', () => load('回复', thread: t.key)),
                      button('取消回复', () => replies[t.key]!.clear()),
                    ],
                  ),
                ] else
                  const Text('等待作者回复'),
              ],
              if (!v.author) ...[
                TextField(
                  key: const ValueKey('question'),
                  controller: question,
                  maxLength: 500,
                  decoration: const InputDecoration(labelText: '仅向作者提问'),
                ),
                button('私密提问', () => load('提问')),
              ],
              const Divider(),
              const Text('实践后另写追评 · 仅本人可见'),
              if (v.posts.single.kind == '菜谱') ...[
                button('添加成品照片', attach),
                const Text('先选虚构照片，再填写文字。仅保留方形缩略图。'),
                if (photo.isNotEmpty) ...[
                  picture(photo),
                  button('移除照片', () => setState(() => photo = '')),
                ],
              ],
              TextField(
                key: const ValueKey('practice'),
                controller: practice,
                maxLength: 500,
                decoration: const InputDecoration(labelText: '仅本人可见的实践心得'),
              ),
              button('已实践，保存追评', () => load('追评')),
              for (final d in v.drafts) ...[
                Text(d.message),
                if (d.picture.isNotEmpty) picture(d.picture),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

class _Picture extends StatefulWidget {
  const _Picture(this.data, {super.key});
  final String data;
  @override
  State<_Picture> createState() => _PictureState();
}

class _PictureState extends State<_Picture> {
  late final provider = MemoryImage(base64Decode(widget.data));
  @override
  void dispose() {
    PaintingBinding.instance.imageCache.evict(provider);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Image(image: provider, height: 156);
}

class _Clip extends StatefulWidget {
  const _Clip(this.data, {super.key});
  final String data;
  @override
  State<_Clip> createState() => _ClipState();
}

class _ClipState extends State<_Clip> {
  VideoPlayerController? player;
  bool failed = false;
  @override
  void initState() {
    super.initState();
    prepare();
  }

  Directory? directory;
  Future<void> prepare() async {
    Directory? dir;
    try {
      await experienceRecovery;
      if (!mounted) return;
      dir = await Directory.systemTemp.createTemp('yy-experience-');
      final file = await File('${dir.path}/preview.mp4')
          .writeAsBytes(base64Decode(widget.data));
      if (!mounted) return;
      directory = dir;
      final p = player = VideoPlayerController.file(file);
      await p.initialize();
      if (!mounted) return;
      await p.setVolume(0);
      if (mounted) setState(() {});
    } catch (_) {
      if (mounted) setState(() => failed = true);
    } finally {
      if (directory == null) await dir?.delete(recursive: true);
    }
  }

  Future<void> release() async {
    try {
      await player?.dispose();
    } finally {
      await directory?.delete(recursive: true);
    }
  }

  @override
  void dispose() {
    release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = player;
    if (failed) return const Text('无法播放，请重新核对');
    if (p == null || !p.value.isInitialized) return const Text('准备视频');
    return Column(
      children: [
        SizedBox(
          height: 144,
          child: AspectRatio(
            aspectRatio: p.value.aspectRatio,
            child: VideoPlayer(p),
          ),
        ),
        TextButton(
          onPressed: () async {
            await p.seekTo(Duration.zero);
            if (mounted) await p.play();
          },
          child: const Text('播放短片'),
        ),
      ],
    );
  }
}

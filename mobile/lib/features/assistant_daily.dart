part of 'assistant.dart';

class _DailyAssistant extends ConsumerStatefulWidget {
  const _DailyAssistant(this.revision, this.onSaved);
  final int revision;
  final VoidCallback? onSaved;

  @override
  ConsumerState<_DailyAssistant> createState() => _DailyAssistantState();
}

class _DailyAssistantState extends ConsumerState<_DailyAssistant> {
  late final repo = ref.read(identityProvider);
  late final owner = repo.diaryOwner();
  final field = TextEditingController();
  final focus = FocusNode();
  final scroll = ScrollController();
  bool writing = false;
  static const channel = MethodChannel('yangyang/conversation');
  final turns = <({String text, bool mine})>[];
  bool answering = false;
  bool? available;
  bool get blocked => writing || answering;

  @override
  void initState() {
    super.initState();
    IdentityRepository.sessionRevision.addListener(reset);
    checkDevice();
  }

  void reset() {
    field.clear();
    turns.clear();
    draft = null;
    saved = error = null;
    focus.unfocus();
  }

  Future<void> checkDevice() async {
    bool enabled = false;
    try {
      enabled = await channel.invokeMethod<bool>('available') == true;
    } on MissingPluginException {
      // This platform offers the local task parser only.
    } on PlatformException {
      enabled = false;
    }
    if (active) setState(() => available = enabled);
  }

  PersonalDraft? draft;
  String? error, saved;
  bool get active =>
      mounted && IdentityRepository.sessionRevision.value == widget.revision;
  Future<bool> verify(String id) async =>
      active && await repo.diaryOwner() == id && active;

  @override
  void dispose() {
    IdentityRepository.sessionRevision.removeListener(reset);
    scroll.dispose();
    field.dispose();
    focus.dispose();
    super.dispose();
  }

  void latest() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (active && scroll.hasClients) {
      scroll.jumpTo(scroll.position.maxScrollExtent);
    }
  });

  void say(String text, {bool mine = false}) {
    turns.add((text: text, mine: mine));
    if (turns.length > 60) turns.removeAt(0);
  }

  Future<void> submit(String id) async {
    final text = field.text.trim();
    if (blocked || !active || text.isEmpty) return;
    final task = RegExp(
      r'^(?:请)?(?:帮我)?(?:记一下|记一件事|记个待办|提醒我|(?:时间)?(?:改到|改成|改为|换到|推迟到))',
    ).hasMatch(text);
    final question = RegExp(r'[吗呢？?]$').hasMatch(text);
    final parsed = question ? null : personalDraft(text, DateTime.now(), draft);
    field.clear();
    setState(() {
      say(text, mine: true);
      error = saved = null;
      if (parsed != null && (task || parsed.exact)) {
        draft = parsed;
      } else if (task && !question) {
        say('还没记下来。请把时间和要做的事写在一起，比如「明天上午十点买花」。');
      } else {
        answering = true;
      }
    });
    if (!answering) {
      focus.unfocus();
      latest();
      return;
    }
    latest();
    String answer;
    try {
      if (!await verify(id)) return;
      final prompt = turns.reversed
          .take(8)
          .toList()
          .reversed
          .map((t) => (t.mine ? '我说：' : '助手：') + t.text)
          .join('\n');
      final reply = available == false
          ? null
          : await channel
                .invokeMethod<String>('reply', prompt)
                .timeout(const Duration(seconds: 30));
      answer = reply?.trim().isNotEmpty == true
          ? reply!.trim()
          : fallback(text);
      if (!await verify(id)) return;
    } on MissingPluginException {
      answer = fallback(text);
    } catch (_) {
      answer = '这次没有生成回复，可以换种说法再试一次。';
    } finally {
      if (active) setState(() => answering = false);
    }
    if (!active) return;
    setState(() => say(answer));
    latest();
  }

  String fallback(String text) {
    if (RegExp(r'^(你好|嗨|在吗|哈喽|早上好)[呀！!？?。]?$').hasMatch(text)) {
      return '我在，今天过得怎么样？';
    }
    if (text.contains('开心') && !text.contains('不开心')) {
      return '听上去今天有件好事。最想留住的是哪一刻？';
    }
    if (text.contains('邀请')) return '可以到「家人」查看和处理邀请。我不会替你发送或接受。';
    if (text.toUpperCase().replaceAll(' ', '').contains('秧秧ID')) {
      return '点首页头像，在个人空间可以复制自己的秧秧 ID。';
    }
    return '这台设备暂时无法使用本机对话模型。你仍可以让我记待办，比如「提醒我明天下午三点取快递」。';
  }

  Future<void> save(String id) async {
    final item = draft;
    if (writing || !active || item == null) return;
    focus.unfocus();
    setState(() {
      writing = true;
      error = null;
    });
    try {
      final result = await showModalBottomSheet<({String title, int due})>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (_) => ValueListenableBuilder(
          valueListenable: IdentityRepository.sessionRevision,
          builder: (_, revision, _) => revision != widget.revision
              ? const SizedBox.shrink()
              : TaskComposer(
                  initialDate: item.date,
                  initialTitle: item.title,
                  initialTime: item.exact
                      ? TimeOfDay.fromDateTime(item.date!)
                      : null,
                ),
        ),
      );
      if (result == null || !active) return;
      if (todoTitle(result.title) == null) {
        setState(() => error = '请填写 1 至 120 个字符的待办内容。');
        return;
      }
      if (!await verify(id)) return;
      final rows = await todoRows(
        id,
        append: result.title,
        dueMs: result.due,
        verify: () => verify(id),
      );
      if (!active) return;
      final when = result.due == 0
          ? '未设日期'
          : localMinute(DateTime.fromMillisecondsSinceEpoch(result.due));
      setState(() {
        saved = '${rows.first.title} · $when';
        draft = null;
        error = null;
      });
      widget.onSaved?.call();
      latest();
    } catch (_) {
      if (active) setState(() => error = '未能保存，请检查本机存储后重试。');
    } finally {
      if (active) setState(() => writing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(identityProvider);
    return ValueListenableBuilder(
      valueListenable: IdentityRepository.sessionRevision,
      builder: (_, revision, _) {
        if (revision != widget.revision) {
          return Scaffold(
            appBar: AppBar(),
            body: const Center(child: Text('账号已切换，请重新打开助手。')),
          );
        }
        return FutureBuilder<String?>(
          future: owner,
          builder: (_, snapshot) {
            final id = snapshot.data;
            if (id == null) {
              return Scaffold(
                appBar: AppBar(),
                body: Center(
                  child: Text(
                    snapshot.connectionState == ConnectionState.done
                        ? '无法核对账号，请返回后重试。'
                        : '正在核对账号…',
                  ),
                ),
              );
            }
            return Scaffold(
              appBar: AppBar(title: const Text('我的助手')),
              body: SafeArea(
                top: false,
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 600),
                    child: Column(
                      children: [
                        Expanded(
                          child: SingleChildScrollView(
                            controller: scroll,
                            keyboardDismissBehavior:
                                ScrollViewKeyboardDismissBehavior.onDrag,
                            padding: const EdgeInsets.fromLTRB(18, 12, 18, 16),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if (turns.isEmpty) ...[
                                  SizedBox(
                                    height:
                                        MediaQuery.sizeOf(context).height *
                                        .105,
                                  ),
                                  Image.asset(
                                    'assets/bud.png',
                                    height: 86,
                                    excludeFromSemantics: true,
                                  ),
                                  const SizedBox(height: 20),
                                  Text(
                                    '今天想聊点什么？',
                                    style: Leaf.title.copyWith(fontSize: 24),
                                    textAlign: TextAlign.center,
                                  ),
                                  const SizedBox(height: 10),
                                  Text(
                                    available == false
                                        ? '本机对话模型暂不可用，仍可记待办、改时间。'
                                        : '只聊你输入的内容，不读取日记或家庭资料。',
                                    style: Leaf.caption,
                                    textAlign: TextAlign.center,
                                  ),
                                ],
                                for (final turn in turns)
                                  bubble(turn.text, turn.mine),
                                if (answering) bubble('正在想…', false),
                                if (draft case final item?) preview(item, id),
                                if (saved case final note?)
                                  Surface(
                                    child: Column(
                                      children: [
                                        const Text(
                                          '已加入个人待办',
                                          style: Leaf.title,
                                        ),
                                        Text(note, style: Leaf.caption),
                                      ],
                                    ),
                                  ),
                                if (error != null)
                                  Text(
                                    error!,
                                    style: const TextStyle(color: Leaf.clay),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
                          child: Column(
                            children: [
                              TextField(
                                controller: field,
                                focusNode: focus,
                                enableSuggestions: false,
                                autocorrect: false,
                                enabled: !writing,
                                textInputAction: TextInputAction.send,
                                maxLength: 500,
                                minLines: 1,
                                maxLines: 4,
                                onSubmitted: (_) => submit(id),
                                decoration: InputDecoration(
                                  counterText: '',
                                  hintText: draft == null
                                      ? '说点什么…'
                                      : '还可以调整时间…',
                                  suffixIcon: Padding(
                                    padding: const EdgeInsets.all(5),
                                    child: IconButton.filled(
                                      tooltip: '发送',
                                      onPressed: blocked
                                          ? null
                                          : () => field.text.trim().isEmpty
                                                ? focus.requestFocus()
                                                : submit(id),
                                      icon: const Icon(
                                        Icons.arrow_upward_rounded,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(height: 8),
                              const Text(
                                '仅在本机处理 · 离开后清空对话',
                                style: Leaf.caption,
                                textAlign: TextAlign.center,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget bubble(String text, bool mine) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: Row(
      mainAxisAlignment: mine ? MainAxisAlignment.end : MainAxisAlignment.start,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!mine) ...[
          Image.asset('assets/bud.png', width: 32, excludeFromSemantics: true),
          const SizedBox(width: 8),
        ],
        Flexible(
          child: Container(
            constraints: BoxConstraints(
              maxWidth: MediaQuery.sizeOf(context).width * .71,
            ),
            decoration: BoxDecoration(
              color: mine ? Leaf.mint : Colors.white,
              borderRadius: BorderRadius.circular(18).copyWith(
                topLeft: Radius.circular(mine ? 18 : 4),
                topRight: Radius.circular(mine ? 4 : 18),
              ),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 12),
            child: Semantics(
              liveRegion: !mine,
              child: SelectableText(
                text,
                style: const TextStyle(
                  fontSize: 16,
                  height: 1.55,
                  color: Leaf.ink,
                ),
              ),
            ),
          ),
        ),
      ],
    ),
  );

  Widget preview(PersonalDraft item, String id) {
    final when = item.date;
    final label = when == null
        ? '未设日期，可在下一步添加'
        : item.exact
        ? localMinute(when)
        : '${localMinute(when).substring(0, 10)} · 下一步核对时间';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Surface(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('个人待办草稿', style: Leaf.caption),
              const SizedBox(height: 10),
              Text(item.title, style: Leaf.title.copyWith(fontSize: 23)),
              const SizedBox(height: 10),
              Row(
                children: [
                  const Icon(
                    Icons.schedule_outlined,
                    size: 18,
                    color: Leaf.green,
                  ),
                  const SizedBox(width: 8),
                  Expanded(child: Text(label)),
                ],
              ),
              const Divider(),
              const Text('还没保存。可以直接改时间，也可以在下一步编辑内容。', style: Leaf.caption),
              const SizedBox(height: 15),
              FilledButton(
                onPressed: blocked ? null : () => save(id),
                child: const Text('核对并保存'),
              ),
              TextButton(
                onPressed: blocked
                    ? null
                    : () {
                        field.clear();
                        setState(() {
                          draft = null;
                          say('已放弃草稿，没有保存。');
                          error = null;
                        });
                      },
                child: const Text('放弃草稿'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

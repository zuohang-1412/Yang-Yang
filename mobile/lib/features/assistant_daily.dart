part of 'assistant.dart';

class _DailyAssistant extends ConsumerStatefulWidget {
  const _DailyAssistant(this.revision, this.onSaved, this.localOnly);
  final bool localOnly;
  final int revision;
  final VoidCallback? onSaved;

  @override
  ConsumerState<_DailyAssistant> createState() => _DailyAssistantState();
}

class _DailyAssistantState extends ConsumerState<_DailyAssistant>
    with WidgetsBindingObserver {
  late final repo = ref.read(identityProvider);
  late final owner = prepare();
  ChatConnection? connection;
  ChatChoice? choice;
  ChatReply? quote;
  int sequence = 0;
  bool get online => choice?.enabled == true;

  Future<String?> prepare() async {
    final id = await repo.diaryOwner();
    if (!active || id == null) return null;
    connection = ChatConnection(repo, id, ref.read(chatClientFactory))
      ..foreground = (() =>
          active &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed)
      ..confirmBudget = (notice) async {
        if (!active ||
            WidgetsBinding.instance.lifecycleState !=
                AppLifecycleState.resumed) {
          return false;
        }
        final ok = await reviewDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
            scrollable: true,
            title: const Text('月度预算提醒'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [Text(notice), controls(c)],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(c, true),
                child: const Text('确认本次调用'),
              ),
            ],
          ),
        );
        return active &&
            ok == true &&
            WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
      };
    if (widget.localOnly || local.adapter != null) return id;
    try {
      choice = await connection!.load();
    } catch (_) {
      error = '模型设置无法读取，本次仅使用本机。';
    }
    return id;
  }

  Future<void> stopExternal(BuildContext dialog, bool remove) async {
    if (!active) return;
    final service = connection!;
    final model = choice?.model;
    local.cancel();
    final saving = remove ? service.erase() : service.disable();
    Navigator.pop(dialog);
    ++sequence;
    reviewVersion++;
    setState(() {
      answering = false;
      writing = false;
      turns.clear();
      quote = null;
      choice = model == null ? null : ChatChoice(model, false);
      error = '已停止外发，正在保存。已发请求可能计费。';
    });
    String message;
    try {
      await saving;
      message = remove ? '已删除本机密钥。已发请求可能计费。' : '已关闭外部 AI，保留本机密钥。已发请求可能计费。';
    } on ChatIssue catch (e) {
      message = e.message;
    }
    if (active && !online) {
      setState(() {
        if (remove && service.currentSettings) choice = null;
        error = message;
      });
    }
  }

  ExternalControls controls(BuildContext c) =>
      ExternalControls((remove) => stopExternal(c, remove));

  Future<void> settings() async {
    final service = connection;
    if (!active || writing || service == null) return;
    focus.unfocus();
    if (answering) stop();
    final changed = await showModalBottomSheet<bool>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: Colors.white,
      builder: (_) => ChatSettings(service, choice),
    );
    if (!active || changed != true) return;
    ChatChoice? next;
    try {
      next = await service.load();
    } catch (_) {
      if (active) {
        setState(() {
          choice = null;
          quote = null;
          error = '未能重读模型设置，本次仅使用本机。';
        });
      }
      return;
    }
    if (!active) return;
    setState(() {
      field.clear();
      draft = null;
      // A new credential can use the same model name.
      turns.clear();
      quote = null;
      choice = next;
      error = null;
    });
  }

  void stop() {
    sequence++;
    local.cancel();
    connection?.cancel();
    if (active) {
      setState(() {
        answering = false;
        error = online ? '已停止等待。已发送的请求仍可能计费。' : null;
      });
    }
  }

  final field = TextEditingController();
  final focus = FocusNode();
  final scroll = ScrollController();
  bool writing = false;
  late final local = LocalDraft(ref.read(localDraftProvider));
  final turns = <({String text, bool mine, ChatReply? citation})>[];
  bool answering = false;
  bool? available;
  bool get blocked => writing || answering;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(reset);
    checkDevice();
  }

  Route<dynamic>? reviewRoute;
  int reviewVersion = 0;

  void dismissReview() {
    reviewVersion++;
    final route = reviewRoute;
    if (route != null && route.isActive) route.navigator?.removeRoute(route);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      dismissReview();
      if (answering) stop();
      connection?.cancel();
    }
  }

  Future<T?> reviewDialog<T>({
    required BuildContext context,
    required WidgetBuilder builder,
  }) async {
    final route = DialogRoute<T>(context: context, builder: builder);
    reviewRoute = route;
    try {
      return await Navigator.of(context, rootNavigator: true).push(route);
    } finally {
      if (identical(route, reviewRoute)) reviewRoute = null;
    }
  }

  void reset() {
    dismissReview();
    local.cancel();
    connection?.close();
    quote = null;
    choice = null;
    sequence++;
    field.clear();
    turns.clear();
    draft = null;
    saved = error = null;
    focus.unfocus();
  }

  Future<void> checkDevice() async {
    final enabled = await local.ready();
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
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(reset);
    local.cancel();
    connection?.close();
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

  void say(String text, {bool mine = false, ChatReply? citation}) {
    turns.add((text: text, mine: mine, citation: citation));
    if (turns.length > 60) turns.removeAt(0);
  }

  Future<bool> confirmReview(ChatReview review) async {
    focus.unfocus();
    final model = choice!.model;
    final ok = await reviewDialog<bool>(
      context: context,
      builder: (c) => ValueListenableBuilder(
        valueListenable: IdentityRepository.sessionRevision,
        builder: (_, revision, _) => revision != widget.revision
            ? const SizedBox.shrink()
            : AlertDialog(
                scrollable: true,
                title: const Text('发送前核对'),
                content: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('硅基流动 · $model · 可能计费', style: Leaf.caption),
                    const Divider(),
                    Text('范围（不发送）：${review.scope}'),
                    const Divider(),
                    const Text('仅本次发送以下内容', style: Leaf.caption),
                    Text(review.content),
                    controls(c),
                  ],
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(c),
                    child: const Text('取消'),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(c, true),
                    child: const Text('确认发送'),
                  ),
                ],
              ),
      ),
    );
    return ok == true && active;
  }

  Future<void> submit(String id, [ChatSource? source]) async {
    final text = field.text.trim();
    if (blocked || !active) return;
    if (text.isEmpty) {
      setState(() => error = '请先输入问题，再选择附加内容。');
      focus.requestFocus();
      return;
    }
    final task = RegExp(
      r'^(?:请)?(?:帮我)?(?:记一下|记一件事|记个待办|提醒我|(?:时间)?(?:改到|改成|改为|换到|推迟到))',
    ).hasMatch(text);
    final question = RegExp(r'[吗呢？?]$').hasMatch(text);
    final parsed = question ? null : personalDraft(text, DateTime.now(), draft);
    final external = online;
    final cited = external ? quote : null;
    final manual =
        source == null &&
        cited == null &&
        ((task && !question) || parsed?.exact == true);
    if (external &&
        !manual &&
        (sensitiveChat(text) || (cited != null && sensitiveChat(cited.text)))) {
      setState(() => error = '可能含有密钥或敏感资料，未发送。请移除后再试。');
      latest();
      return;
    }
    ChatReview? review;
    if (cited != null) source = ChatSource.quote;
    if (source != null) {
      if (!external) return;
      focus.unfocus();
      final version = reviewVersion;
      setState(() => writing = true);
      try {
        final options = await connection!.preview(
          choice!.model,
          text,
          source,
          quote: cited,
        );
        if (!mounted || !active || version != reviewVersion) return;
        if (options.isEmpty) throw const ChatIssue('没有可附加的已授权记录。');
        review = options.length == 1
            ? options.single
            : await reviewDialog<ChatReview>(
                context: context,
                builder: (c) => SimpleDialog(
                  title: Text('选择${source!.label}'),
                  children: [
                    controls(c),
                    for (final option in options)
                      SimpleDialogOption(
                        onPressed: () => Navigator.pop(c, option),
                        child: Text(option.scope),
                      ),
                  ],
                ),
              );
        if (!active ||
            version != reviewVersion ||
            review == null ||
            !await confirmReview(review) ||
            version != reviewVersion ||
            field.text.trim() != text) {
          connection?.cancel();
          return;
        }
      } catch (e) {
        if (active && version == reviewVersion) {
          setState(() => error = e is ChatIssue ? e.message : '无法核对资料或权限，未发送。');
        }
        return;
      } finally {
        if (active) setState(() => writing = false);
      }
    }
    if (!active || blocked) return;
    final request = ++sequence;
    bool current() => active && request == sequence;
    field.clear();
    setState(() {
      quote = null;
      say(text, mine: true);
      error = saved = null;
      if (review == null && parsed != null && (task || parsed.exact)) {
        draft = parsed;
      } else if (review == null && task && !question) {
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
      if (!await verify(id) || !current()) return;
      if (external) {
        answer = await connection!.send(choice!.model, text, review: review);
      } else {
        final prompt = turns.reversed
            .take(8)
            .toList()
            .reversed
            .map((t) => (t.mine ? '我说：' : '助手：') + t.text)
            .join('\n');
        final reply = await local.generate(prompt, current);
        answer = reply?.trim().isNotEmpty == true
            ? reply!.trim()
            : fallback(text);
      }
      if (!await verify(id) || !current()) return;
      if (external && connection!.lastReply == null) return;
      setState(
        () => say(answer, citation: external ? connection!.lastReply : null),
      );
    } on MissingPluginException {
      if (current()) {
        setState(() => say(external ? '无法访问本机安全存储。' : fallback(text)));
      }
    } catch (issue) {
      if (current()) {
        setState(() {
          error = issue is ChatIssue ? issue.message : '这次未能获取回复，未自动重发。';
          if (field.text.isEmpty) {
            field.text = text;
            quote = cited;
          }
        });
      }
    } finally {
      if (current()) {
        setState(() => answering = false);
        latest();
      }
    }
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
    return '本机对话模型暂不可用。点顶部「选择模型」，填写硅基流动 API Key 后即可使用在线对话。';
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
    return PopScope(
      onPopInvokedWithResult: (popped, _) {
        if (popped) {
          sequence++;
          connection?.close();
        }
      },
      child: ValueListenableBuilder(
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
                appBar: AppBar(
                  toolbarHeight: 72,
                  actions: [
                    IconButton(
                      tooltip: "AI 使用中心",
                      icon: const Icon(Icons.bar_chart),
                      onPressed: connection == null
                          ? null
                          : () => reviewDialog<void>(
                              context: context,
                              builder: (c) => ChatUsage(
                                connection!,
                                choice,
                                stop: (remove) => stopExternal(c, remove),
                              ),
                            ),
                    ),
                  ],
                  title: TextButton(
                    onPressed: writing || widget.localOnly ? null : settings,
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 4,
                      ),
                    ),
                    child: MediaQuery.withClampedTextScaling(
                      maxScaleFactor: 1.25,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text('我的助手', style: Leaf.title),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: Text(
                                  online
                                      ? choice!.model.split('/').last
                                      : widget.localOnly
                                      ? '本机模式'
                                      : '选择模型',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              const Icon(
                                Icons.keyboard_arrow_down_rounded,
                                size: 17,
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                body: SafeArea(
                  top: false,
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 600),
                      child: Column(
                        children: [
                          if (online)
                            PopupMenuButton<String>(
                              tooltip: '切换家庭范围',
                              onSelected: (key) {
                                if (!active) return;
                                dismissReview();
                                try {
                                  connection!.switchHome(
                                    key.isEmpty ? null : key,
                                  );
                                } on ChatIssue catch (issue) {
                                  setState(() => error = issue.message);
                                  return;
                                }
                                setState(() {
                                  sequence++;
                                  answering = false;
                                  turns.clear();
                                  field.clear();
                                  quote = null;
                                  draft = null;
                                  saved = null;
                                  error = '已切换范围，原草稿已清除。已发送的请求可能计费。';
                                });
                              },
                              itemBuilder: (_) => [
                                const PopupMenuItem(
                                  value: '',
                                  child: Text('本人'),
                                ),
                                for (final e in connection!.homes.entries)
                                  PopupMenuItem(
                                    value: e.key,
                                    child: Text(e.value),
                                  ),
                              ],
                              child: Text(
                                '范围 · ${connection!.scopeLabel} ▾',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          Expanded(
                            child: SingleChildScrollView(
                              controller: scroll,
                              keyboardDismissBehavior:
                                  ScrollViewKeyboardDismissBehavior.onDrag,
                              padding: const EdgeInsets.fromLTRB(
                                18,
                                12,
                                18,
                                16,
                              ),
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
                                      online
                                          ? '仅发本次问题及确认内容。切换范围清空对话。勿输入凭据、照片、位置、日记、儿童或健康资料。'
                                          : widget.localOnly
                                          ? '离线时可手记待办、修改时间，仍可在使用中心停用外发。'
                                          : available == false
                                          ? '点上方「选择模型」开启在线对话。\n本机仍可记待办、改时间。'
                                          : '只聊你输入的内容，不读取日记或家庭资料。',
                                      style: Leaf.caption,
                                      textAlign: TextAlign.center,
                                    ),
                                  ],
                                  for (final turn in turns) ...[
                                    bubble(turn.text, turn.mine),
                                    if (online && turn.citation != null)
                                      Align(
                                        alignment: Alignment.centerLeft,
                                        child: Padding(
                                          padding: const EdgeInsets.only(
                                            left: 36,
                                          ),
                                          child: TextButton.icon(
                                            onPressed: blocked
                                                ? null
                                                : () {
                                                    setState(
                                                      () =>
                                                          quote = turn.citation,
                                                    );
                                                    focus.requestFocus();
                                                  },
                                            icon: const Icon(
                                              Icons.format_quote_rounded,
                                              size: 17,
                                            ),
                                            label: const Text('引用回复'),
                                          ),
                                        ),
                                      ),
                                  ],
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
                                if (quote case final cited?)
                                  Row(
                                    children: [
                                      const Icon(
                                        Icons.format_quote_rounded,
                                        color: Leaf.green,
                                      ),
                                      const SizedBox(width: 6),
                                      Expanded(
                                        child: Text(
                                          cited.text,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: Leaf.caption,
                                        ),
                                      ),
                                      IconButton(
                                        tooltip: '取消引用',
                                        onPressed: () =>
                                            setState(() => quote = null),
                                        icon: const Icon(Icons.close, size: 18),
                                      ),
                                    ],
                                  ),
                                TextField(
                                  controller: field,
                                  focusNode: focus,
                                  enableSuggestions: false,
                                  autocorrect: false,
                                  enabled: !writing,
                                  readOnly: answering,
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
                                    prefixIcon: online && quote == null
                                        ? PopupMenuButton<ChatSource>(
                                            tooltip: '附加内容',
                                            enabled: !blocked,
                                            icon: const Icon(
                                              Icons.add_circle_outline,
                                            ),
                                            onSelected: (source) =>
                                                submit(id, source),
                                            itemBuilder: (_) => [
                                              for (final source
                                                  in ChatSource.values)
                                                if (source != ChatSource.quote)
                                                  PopupMenuItem(
                                                    value: source,
                                                    child: Text(source.label),
                                                  ),
                                            ],
                                          )
                                        : null,
                                    suffixIcon: Padding(
                                      padding: const EdgeInsets.all(5),
                                      child: IconButton.filled(
                                        tooltip: answering ? '停止' : '发送',
                                        onPressed: answering
                                            ? stop
                                            : blocked
                                            ? null
                                            : () => field.text.trim().isEmpty
                                                  ? focus.requestFocus()
                                                  : submit(id),
                                        icon: Icon(
                                          answering
                                              ? Icons.stop_rounded
                                              : Icons.arrow_upward_rounded,
                                          color: Colors.white,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  online
                                      ? (quote == null
                                            ? '硅基流动 · ${choice!.model} · 只发送本条输入 · 可能计费'
                                            : '硅基流动 · ${choice!.model} · 含引用，发送前可核对 · 可能计费')
                                      : '仅在本机处理 · 离开后清空对话',
                                  style: Leaf.caption.copyWith(fontSize: 12),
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
      ),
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

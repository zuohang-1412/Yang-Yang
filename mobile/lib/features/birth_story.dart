import 'package:material_ui/material_ui.dart';

import 'identity/data/identity_repository.dart';

class BirthStory extends StatefulWidget {
  const BirthStory(this.repo, this.owner, {super.key});
  final IdentityRepository repo;
  final String owner;
  @override
  State<BirthStory> createState() => _StoryState();
}

class _StoryState extends State<BirthStory> with WidgetsBindingObserver {
  final revision = IdentityRepository.sessionRevision.value;
  final scope = IdentityRepository.receiptScope.value;
  final drafts = <String, TextEditingController>{};
  List<LetterChild> options = [];
  LetterChild? selected;
  List<String> stories = [];
  List<BabyLetter> linked = [];
  bool busy = false, locked = false;
  String? error;

  bool get active =>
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
    load();
  }

  void lock() {
    if (mounted && !locked) {
      setState(() {
        locked = true;
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) lock();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(lock);
    IdentityRepository.receiptScope.removeListener(lock);
    for (final draft in drafts.values) {
      draft.dispose();
    }
    super.dispose();
  }

  Future<void> load({
    LetterChild? child,
    bool save = false,
    bool letters = false,
  }) async {
    if (busy || !active) return;
    final before = stories;
    setState(() {
      busy = true;
      selected = null;
      stories = [];
      linked = [];
      error = null;
    });
    try {
      if (child == null) {
        final result = await widget.repo.letterChildren(widget.owner, revision);
        if (active) options = result;
      } else {
        final draft = drafts.putIfAbsent(
          child.storySlot,
          () => TextEditingController(),
        );
        final result = await widget.repo.birthStories(
          widget.owner,
          revision,
          child,
          active: () => active,
          expected: save ? before : null,
          body: save ? draft.text : null,
        );
        if (!active) return;
        if (letters) {
          linked = await widget.repo.storyLetters(
            widget.owner,
            revision,
            child,
            active: () => active,
          );
          if (!active) return;
          if (linked.isEmpty) error = '暂无关联。可在个人工具的私人书信中选择这份档案。';
        }
        stories = result;
        selected = child;
        if (save) draft.clear();
      }
    } catch (_) {
      options = [];
      error = '无法确认权限或记录有变化。请联网重新查找，回看后再提交。草稿保留到离开本页。';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final child = selected;
    return Scaffold(
      appBar: AppBar(title: const Text('给宝宝留出生故事')),
      body: !active
          ? const Center(child: Text('已锁定，请返回重新进入'))
          : SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text('仅自己在本机可见。先核对小家和已有档案，同名同生日也要分别选择。'),
                  if (error != null) Text(error!),
                  if (busy)
                    const LinearProgressIndicator()
                  else ...[
                    OutlinedButton(
                      onPressed: () => load(),
                      child: const Text('重新查找已有档案'),
                    ),
                    for (final item in options)
                      TextButton(
                        onPressed: () => load(child: item),
                        child: Text(item.label),
                      ),
                    if (error == null)
                      const Text(
                        '这里只显示你能代管的档案。请先返回核对家庭名单，确需新建时从「添加孩子」或「为孩子建家」完成监护同意。',
                      ),
                    if (child != null) ...[
                      const Divider(),
                      Text(
                        '正在记录 · ${child.label}',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const Text('切换档案会保留本页草稿。离开或锁定后未保存的文字会丢失。'),
                      TextField(
                        key: ValueKey(child.storySlot),
                        controller: drafts[child.storySlot],
                        minLines: 3,
                        maxLines: 6,
                        maxLength: 2000,
                        decoration: const InputDecoration(
                          labelText: '第一次见到你的那天',
                        ),
                      ),
                      FilledButton(
                        onPressed: () {
                          if (drafts[child.storySlot]!.text.trim().isEmpty) {
                            setState(() => error = '请先写下故事');
                            return;
                          }
                          if (stories.contains(
                            drafts[child.storySlot]!.text.trim(),
                          )) {
                            setState(() => error = '这篇故事已经保存，请在下方回看');
                            return;
                          }
                          load(child: child, save: true);
                        },
                        child: const Text('保存出生故事'),
                      ),
                      for (final story in stories.reversed)
                        Card(
                          child: Padding(
                            padding: const EdgeInsets.all(14),
                            child: Text(story),
                          ),
                        ),
                      OutlinedButton(
                        onPressed: () => load(child: child, letters: true),
                        child: const Text('查看本人已关联的信件'),
                      ),
                      for (final row in linked)
                        Text('${row.date} · ${row.body}'),
                    ],
                  ],
                ],
              ),
            ),
    );
  }
}

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'identity/data/identity_repository.dart';

class FirstMoments extends StatefulWidget {
  const FirstMoments(this.repo, this.owner, {super.key});
  final IdentityRepository repo;
  final String owner;
  @override
  State<FirstMoments> createState() => _FirstState();
}

class _FirstState extends State<FirstMoments> with WidgetsBindingObserver {
  final revision = IdentityRepository.sessionRevision.value;
  final scope = IdentityRepository.receiptScope.value;
  final title = TextEditingController(),
      day = TextEditingController(
        text: DateTime.now().toString().split(' ').first,
      );
  List<LetterChild> people = [];
  LetterChild? selected;
  List<FirstMoment> rows = [];
  bool locked = false, busy = false, ready = false;
  String? error;
  late final Timer timer;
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
    timer = Timer.periodic(
      const Duration(seconds: 10),
      (_) => load(selected, check: true),
    );
    load(null);
  }

  void lock() {
    if (mounted && !locked) setState(() => locked = true);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) lock();
  }

  @override
  void dispose() {
    timer.cancel();
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(lock);
    IdentityRepository.receiptScope.removeListener(lock);
    day.dispose();
    title.dispose();
    super.dispose();
  }

  Future<void> load(
    LetterChild? person, {
    FirstMoment? change,
    bool check = false,
  }) async {
    if (!active || busy || check && !ready) return;
    if (check && person == null) return;
    if (person != selected) {
      title.clear();
      day.text = DateTime.now().toString().split(' ').first;
    }
    setState(() {
      busy = true;
      if (!check) {
        error = null;
        ready = false;
        rows = [];
      }
    });
    try {
      final list = await widget.repo.letterChildren(widget.owner, revision);
      if (!active) return;
      if (person != null && !list.contains(person)) throw StateError('权限变化');
      if (!check) {
        rows = await widget.repo.firstMoments(
          widget.owner,
          revision,
          person,
          active: () => active,
          change: change,
        );
        if (change != null) title.clear();
      }
      people = list;
      selected = person;
      ready = true;
    } catch (_) {
      people = [];
      rows = [];
      ready = false;
      title.clear();
      error = '无法核对账号或代管权限，请联网重试';
    } finally {
      if (active) setState(() => busy = false);
    }
  }

  void save() {
    final entry = FirstMoment(day.text.trim(), title.text.trim(), true);
    try {
      entry.validate();
    } on FormatException catch (e) {
      setState(() => error = e.message);
      return;
    }
    load(selected, change: entry);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('人生第一次')),
    body: !active
        ? const Center(child: Text('已锁定，请返回重新进入'))
        : SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('记录人是我，清单仅自己在本机可见。取消标记仍保留原记录。'),
                if (error != null) Text(error!),
                if (!ready && !busy)
                  TextButton(
                    onPressed: () => load(null),
                    child: const Text('重新核对'),
                  ),
                if (ready) ...[
                  const Text('这是谁的第一次？'),
                  for (final p in <LetterChild?>[null, ...people])
                    TextButton(
                      onPressed: busy || selected == p ? null : () => load(p),
                      child: Text(
                        '${selected == p ? "✓ " : ""}${p?.label ?? "自己"}',
                      ),
                    ),
                  TextField(
                    controller: title,
                    maxLength: 80,
                    decoration: const InputDecoration(labelText: '第一次做了什么'),
                  ),
                  TextField(
                    controller: day,
                    decoration: const InputDecoration(
                      labelText: '实际日期（年-月-日）',
                      hintText: '2024-02-29',
                    ),
                  ),
                  FilledButton(
                    onPressed: busy ? null : save,
                    child: const Text('保存并标记'),
                  ),
                  for (final marked in [true, false]) ...[
                    Text(
                      marked ? '我的第一次清单' : '未标记的原记录',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    for (final row in rows.where((r) => r.marked == marked))
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(row.title),
                        subtitle: Text(row.day),
                        trailing: TextButton(
                          onPressed: busy
                              ? null
                              : () => load(selected, change: row.toggle),
                          child: Text(marked ? '取消标记' : '标记第一次'),
                        ),
                      ),
                  ],
                ] else if (busy)
                  const Text('正在核对…'),
              ],
            ),
          ),
  );
}

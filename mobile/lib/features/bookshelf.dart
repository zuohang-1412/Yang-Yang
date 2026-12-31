import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../api/client.g.dart';
import 'identity/data/identity_repository.dart';

String shelfPosition(String medium, int position, int count) => count == 0
    ? '未读'
    : medium == '音频'
    ? '${position ~/ 60}:${(position % 60).toString().padLeft(2, '0')}'
    : '第 $position 页';

class Bookshelf extends StatefulWidget {
  const Bookshelf(this.repo, this.owner, {super.key});
  final IdentityRepository repo;
  final String owner;
  @override
  State<Bookshelf> createState() => _ShelfState();
}

class _ShelfState extends State<Bookshelf> with WidgetsBindingObserver {
  final session = IdentityRepository.sessionRevision.value;
  final inputs = List.generate(8, (_) => TextEditingController());
  ShelfBoard? board;
  Timer? timer;
  int epoch = 0;
  bool active = true, busy = false;
  String message = '', medium = '纸书', selected = '', home = '';
  String value(int index) => inputs[index].text.trim();
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(clear);
    IdentityRepository.receiptScope.addListener(clear);
    refresh();
  }

  void cancelRead() {
    for (final c in inputs.skip(5)) {
      c.clear();
    }
    selected = '';
  }

  void resetEntry() {
    for (final c in inputs.take(5)) {
      c.clear();
    }

    medium = '纸书';
  }

  void clear() {
    timer?.cancel();
    epoch++;
    cancelRead();
    resetEntry();
    home = '';
    setState(() {
      board = null;
      busy = false;
      message = '请重新核对授权';
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    active = state == AppLifecycleState.resumed;
    clear();
    if (active) refresh();
  }

  @override
  void dispose() {
    timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(clear);
    IdentityRepository.receiptScope.removeListener(clear);
    for (final c in inputs) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> refresh([ShelfChange? change]) async {
    if (!active ||
        busy ||
        session != IdentityRepository.sessionRevision.value) {
      return;
    }
    timer?.cancel();
    final ticket = ++epoch;
    if (change != null) {
      setState(() {
        busy = true;
        message = '正在核对…';
      });
    }
    try {
      final next = await widget.repo
          .authenticatedOwner(widget.owner, (api, t) async {
            if (change != null) await api.writeShelf(change, t);
            return api.familyShelf(t);
          })
          .timeout(const Duration(seconds: 3));
      if (!mounted || ticket != epoch) return;
      final old = board;
      setState(() {
        if (change != null) {
          if (change.action == 'add') resetEntry();
          if (change.action == 'read') cancelRead();
          message = '已更新';
        }
        if (selected.isNotEmpty) {
          final latest = next.books
              .where((b) => b.book == selected)
              .firstOrNull;
          if (latest == null) {
            cancelRead();
            message = '授权已变化，请重新核对';
          } else if (change == null &&
              old != null &&
              !old.books.any(
                (b) => b.book == selected && b.revision == latest.revision,
              )) {
            message = '进度有变化，请核对后再记录';
          }
        }
        if (!next.contacts.any((c) => c.owner == home)) {
          resetEntry();
          home = '';
        }
        home = home.isEmpty && next.contacts.isNotEmpty
            ? next.contacts.first.owner
            : home;
        busy = false;
        board = next;
      });
      timer = Timer(const Duration(seconds: 2), refresh);
    } catch (_) {
      if (!mounted || ticket != epoch) return;
      clear();
      setState(() => message = '无法核对，请联网刷新后确认进度与授权');
    }
  }

  Widget field(int i, String label, int limit) => TextField(
    controller: inputs[i],
    maxLength: limit,
    enabled: !busy,
    keyboardType: i == 6 ? TextInputType.number : null,
    decoration: InputDecoration(labelText: label),
  );
  Widget button(String label, VoidCallback fn) =>
      OutlinedButton(onPressed: busy ? null : fn, child: Text(label));
  void add() {
    if (List.generate(5, value).any((v) => v.isEmpty)) {
      setState(() => message = '请填齐读者、书名、语言、级别和版本');
      return;
    }
    refresh(
      ShelfChange(
        action: 'add',
        book: const Uuid().v4(),
        revision: 0,
        owner: home,
        medium: medium,
        subject: value(0),
        title: value(1),
        language: value(2),
        level: value(3),
        edition: value(4),
      ),
    );
  }

  void read(ShelfItem b, String mode) {
    final n = int.tryParse(value(6));
    if (value(5).isEmpty ||
        n == null ||
        n < (b.medium == '音频' ? 0 : 1) ||
        n > 999999) {
      setState(() => message = '请填章节和有效页码或秒数');
      return;
    }
    refresh(
      ShelfChange(
        action: 'read',
        book: b.book,
        revision: b.revision,
        mode: mode,
        position: n,
        chapter: value(5),
        question: value(7),
      ),
    );
  }

  Widget item(ShelfItem b, List<ShelfContact> contacts) {
    final people = contacts.where(
      (c) => c.owner == b.owner && c.reader != b.owner,
    );
    final source = contacts
        .where(
          (c) => b.mine
              ? c.owner == b.owner && c.reader == b.owner
              : c.reader == b.owner,
        )
        .first;
    final target = people.where((c) => c.reader == b.reader).firstOrNull;
    return Card(
      key: ValueKey(b.book),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '${b.subject} · ${b.title}',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            Text('${source.home} · ${b.mine ? "我登记的" : "来自 ${source.name}"}'),
            Text('${b.medium} · ${b.language} · ${b.level} · ${b.edition}'),
            Text(
              '${b.chapter} ${shelfPosition(b.medium, b.position, b.joint + b.solo)} · 共读 ${b.joint} 次 · 自读 ${b.solo} 次',
            ),
            if (b.questions.isNotEmpty) Text('我记的提问（仅自己可见）\n${b.questions}'),
            if (selected != b.book)
              button(
                '接着读',
                () => setState(() {
                  if (selected.isNotEmpty &&
                      inputs.skip(5).any((c) => c.text.isNotEmpty)) {
                    message = '请先保存当前进度或放弃本次填写';
                    return;
                  }
                  cancelRead();
                  selected = b.book;
                }),
              )
            else ...[
              field(5, '本次读到的章节', 48),
              field(6, b.medium == '音频' ? '时间点（总秒数）' : '页码', 6),
              field(7, '孩子的提问（选填，仅自己可见）', 160),
              Wrap(
                children: [
                  button('记共读', () => read(b, 'joint')),
                  button('记自读', () => read(b, 'solo')),
                  button('放弃本次填写', () => setState(cancelRead)),
                ],
              ),
            ],
            if (b.mine && b.reader.isNotEmpty)
              button(
                '撤回接读 · ${target?.name ?? "原成员"}',
                () => refresh(
                  ShelfChange(
                    action: 'revoke',
                    book: b.book,
                    revision: b.revision,
                  ),
                ),
              )
            else if (b.mine && people.isNotEmpty) ...[
              const Text('仅分享这版的读者、书目信息、章节、位置与次数，允许对方更新进度。'),
              for (final c in people)
                button(
                  '授权接读 · ${c.name}',
                  () => refresh(
                    ShelfChange(
                      action: 'grant',
                      book: b.book,
                      revision: b.revision,
                      reader: c.reader,
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final data = board;
    return Scaffold(
      appBar: AppBar(
        title: const Text('家庭书架'),
        actions: [
          IconButton(
            onPressed: busy ? null : () => refresh(),
            icon: const Icon(Icons.refresh),
            tooltip: '刷新书架',
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            if (message.isNotEmpty) Text(message),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (data != null) ...[
                      if (data.contacts.isEmpty)
                        const Text('加入家庭后可登记书目')
                      else ...[
                        for (final b in data.books) item(b, data.contacts),
                        if (data.books.isEmpty) const Text('暂无书目'),
                        if (selected.isEmpty)
                          ExpansionTile(
                            title: const Text('登记新书'),
                            children: [
                              const Text('只填书目信息，不粘贴原文或音频。默认仅自己可见，与私人阅读计划分开。'),
                              Wrap(
                                children: [
                                  for (final c in data.contacts.where(
                                    (c) => c.owner == c.reader,
                                  ))
                                    ChoiceChip(
                                      label: Text(c.home),
                                      selected: home == c.owner,
                                      onSelected: busy
                                          ? null
                                          : (_) =>
                                                setState(() => home = c.owner),
                                    ),
                                ],
                              ),
                              Wrap(
                                children: [
                                  for (final m in ['纸书', '绘本', '音频'])
                                    ChoiceChip(
                                      label: Text(m),
                                      selected: m == medium,
                                      onSelected: busy
                                          ? null
                                          : (_) => setState(() => medium = m),
                                    ),
                                ],
                              ),
                              field(0, '读者称呼', 24),
                              field(1, '书名', 64),
                              field(2, '语言', 24),
                              field(3, '级别', 24),
                              field(4, '版本', 40),
                              button('入架（未读）', add),
                            ],
                          ),
                      ],
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

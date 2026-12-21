import '../api/client.g.dart';
import 'identity/data/identity_repository.dart';

import 'package:material_ui/material_ui.dart';

import 'diary_store.dart';

class Todos extends StatefulWidget {
  const Todos({
    super.key,
    required this.repo,
    required this.owner,
    required this.verify,
  });
  final IdentityRepository repo;
  final String owner;
  final Future<bool> Function() verify;
  @override
  State<Todos> createState() => _TodosState();
}

class _TodosState extends State<Todos> {
  final input = TextEditingController();
  List<TodoRow> items = [];
  bool busy = true;
  String message = '';
  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void dispose() {
    draft.dispose();
    input.dispose();
    super.dispose();
  }

  Future<void> load() async {
    try {
      final data = await todoRows(widget.owner);
      if (mounted && await widget.verify() && mounted) {
        setState(() {
          items = data;
          busy = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => message = '读取失败，请重新打开待办');
    }
  }

  Future<void> save() async {
    if (busy) return;
    final title = todoTitle(input.text);
    if (title == null) {
      setState(() => message = '请输入 1 至 120 个字符的单行待办');
      return;
    }
    setState(() {
      busy = true;
      message = '';
    });
    try {
      if (!mounted || !await widget.verify() || !mounted) return;
      final next = await todoRows(
        widget.owner,
        append: title,
        verify: widget.verify,
      );
      if (!mounted) return;
      input.clear();
      setState(() {
        items = next;
        message = '已保存到本机';
      });
    } catch (_) {
      if (mounted) setState(() => message = '保存失败，请重试');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  TodoBoard? board;
  String? choosing;
  final draft = TextEditingController();

  Future<void> change({
    TodoRow? item,
    String? local,
    Candidate? to,
    AssignedTodo? accept,
  }) async {
    if (busy) return;
    setState(() {
      busy = true;
      message = '';
    });
    try {
      if (!await widget.verify() || !mounted) return;
      if (local != null) {
        if (local.trim().isEmpty || board != null) return;
        await todoState(
          widget.owner,
          item!.id,
          'draft:${local.trim()}',
          widget.verify,
        );
        draft.clear();
      } else {
        if (to != null) {
          await todoState(
            widget.owner,
            item!.id,
            'retry:${to.ref}',
            widget.verify,
          );
          if (!mounted || !await widget.verify() || !mounted) return;
        }
        final result = await widget.repo.authenticated((api, token) async {
          if (!await widget.verify() || !mounted) throw StateError('identity');
          if (accept != null) {
            return api.acceptTodo(
              AcceptTodo(requestId: accept.requestId),
              token,
            );
          }
          if (to != null) {
            return api.sendTodo(
              SendTodo(todo: item!.id, title: item.title, recipient: to.ref),
              token,
            );
          }
          return api.todoBoard(token);
        });
        if (!mounted || !await widget.verify() || !mounted) return;
        for (final row in items) {
          final match = result.items
              .where((r) => !r.incoming && r.todo == row.id)
              .firstOrNull;
          if (match != null && row.state != 'sent') {
            await todoState(widget.owner, row.id, 'sent', widget.verify);
          }
        }
        board = result;
      }
      choosing = null;
      await load();
    } catch (_) {
      if (mounted) await load();
      if (mounted) {
        setState(() {
          board = null;
          message = '未能核对指派，请联网刷新后确认结果';
        });
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  List<Widget> controls(TodoRow row) {
    final sent = board?.items
        .where((r) => !r.incoming && r.todo == row.id)
        .firstOrNull;
    final state = row.state;
    final retry = board?.people
        .where((p) => state == 'retry:${p.ref}')
        .firstOrNull;
    final editable = state == null || state.startsWith('draft:');
    final status = sent == null
        ? state == null
              ? '未指派'
              : editable
              ? '待发送草稿 · ${state.substring(6)}'
              : board == null
              ? '指派状态待联网核对'
              : '申请暂不可见，请核对资格或刷新'
        : sent.accepted
        ? '负责人 · ${sent.name}'
        : '待确认 · ${sent.name}';
    return [
      Text('${row.title} · $status'),
      if (sent == null && retry != null)
        TextButton(
          onPressed: busy ? null : () => change(item: row, to: retry),
          child: Text('重试原申请给 ${retry.name}'),
        ),
      if (sent == null && editable)
        TextButton(
          onPressed: busy
              ? null
              : () => setState(() {
                  draft.clear();
                  choosing = choosing == row.id ? null : row.id;
                }),
          child: const Text('指派负责人'),
        ),
      if (choosing == row.id && board == null) ...[
        TextField(
          controller: draft,
          maxLength: 48,
          decoration: const InputDecoration(labelText: '拟指派给谁（仅本机）'),
        ),
        TextButton(
          onPressed: busy ? null : () => change(item: row, local: draft.text),
          child: const Text('保存待发送草稿'),
        ),
      ],
      if (choosing == row.id && board != null) ...[
        if (board!.people.isEmpty) const Text('暂无符合条件的家庭成员'),
        for (final person in board!.people)
          TextButton(
            onPressed: busy ? null : () => change(item: row, to: person),
            child: Text('发送申请给 ${person.name}'),
          ),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      TextField(
        controller: input,
        enabled: !busy,
        decoration: const InputDecoration(labelText: '待办内容', hintText: '周末去看海'),
      ),
      FilledButton(onPressed: busy ? null : save, child: const Text('保存待办')),
      if (message.isNotEmpty) Text(message),
      const Text('仅同步指派申请。发送后对方可见待办标题，接受不会授予设备权限。'),
      TextButton(
        onPressed: busy
            ? null
            : () => setState(() {
                if (board != null) {
                  board = null;
                  choosing = null;
                } else {
                  change();
                }
              }),
        child: Text(board == null ? '开启本次指派同步' : '关闭指派同步'),
      ),
      if (board != null)
        TextButton(
          onPressed: busy ? null : () => change(),
          child: const Text('刷新指派'),
        ),
      for (final r in board?.items ?? <AssignedTodo>[])
        if (r.incoming) ...[
          Text('${r.title} · 来自 ${r.name} · ${r.accepted ? "负责人 · 我" : "待确认"}'),
          if (!r.accepted)
            TextButton(
              onPressed: busy ? null : () => change(accept: r),
              child: const Text('接受指派'),
            ),
        ],
      for (final item in items) ...controls(item),
      const Divider(),
    ],
  );
}

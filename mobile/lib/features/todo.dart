import 'package:material_ui/material_ui.dart';

import 'diary_store.dart';

class Todos extends StatefulWidget {
  const Todos({super.key, required this.owner, required this.verify});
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
      for (final item in items)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Text('${item.title} · 未指派'),
        ),
      const Divider(),
    ],
  );
}

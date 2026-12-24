import 'package:material_ui/material_ui.dart';

import 'identity/data/identity_repository.dart';

class ChildHome extends StatefulWidget {
  const ChildHome(this.repo, this.owner, {super.key});
  final IdentityRepository repo;
  final String owner;
  @override
  State<ChildHome> createState() => _ChildHomeState();
}

class _ChildHomeState extends State<ChildHome> with WidgetsBindingObserver {
  final revision = IdentityRepository.sessionRevision.value;
  int generation = 0;
  Map<LetterChild, HomeChoice> rows = {};
  LetterChild? selected;
  bool settings = false, foreground = true;
  bool busy = false, failed = false;

  @override
  void initState() {
    super.initState();
    IdentityRepository.sessionRevision.addListener(clear);
    IdentityRepository.receiptScope.addListener(clear);
    WidgetsBinding.instance.addObserver(this);
    load(generation);
  }

  @override
  void dispose() {
    IdentityRepository.sessionRevision.removeListener(clear);
    IdentityRepository.receiptScope.removeListener(clear);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    clear();
    if (foreground) load(generation);
  }

  void clear() {
    generation++;
    setState(() {
      settings = busy = failed = false;
      rows = {};
      selected = null;
    });
  }

  Future<void> load(
    int rendered, {
    bool edit = false,
    LetterChild? child,
    HomeChoice? expected,
    HomeEntry? entry,
  }) async {
    if (!mounted ||
        !foreground ||
        busy ||
        rendered != generation ||
        revision != IdentityRepository.sessionRevision.value) {
      return;
    }
    final ticket = ++generation;
    bool active() =>
        mounted &&
        ticket == generation &&
        revision == IdentityRepository.sessionRevision.value;
    setState(() {
      busy = true;
      failed = false;
      rows = {};
      selected = null;
      settings = edit;
    });
    try {
      if (entry != null) {
        await widget.repo.homeChoice(
          widget.owner,
          revision,
          child!,
          active: active,
          expected: expected!,
          choose: entry,
        );
        if (!active()) return;
      }
      final next = await widget.repo.homeChoices(
        widget.owner,
        revision,
        settings: edit,
      );
      if (active()) {
        setState(() {
          rows = next;
          selected = next.containsKey(child) ? child : null;
          busy = false;
        });
      }
    } catch (_) {
      if (active()) {
        clear();
        setState(() => failed = true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final child = selected;
    final before = rows[child];
    final ticket = generation;
    final editing = settings;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final row in rows.entries)
          if (row.value.entry case final entry?)
            ListTile(
              leading: Icon(
                entry == HomeEntry.reading ? Icons.menu_book : Icons.restaurant,
              ),
              title: Text(
                entry == HomeEntry.reading ? '首页入口 · 阅读' : '首页入口 · 喂养',
              ),
              subtitle: Text('${row.key.label}\n已保留入口，记录功能尚未开放。'),
            ),
        TextButton.icon(
          onPressed: busy ? null : () => load(ticket, edit: !editing),
          icon: const Icon(Icons.tune),
          label: Text(editing ? '收起设置' : '按人选择首页'),
        ),
        if (busy && editing)
          const LinearProgressIndicator()
        else if (failed)
          const Text('无法确认权限或选择有变化，请联网重新选择档案。')
        else if (editing && !busy) ...[
          const Text('仅在本机为自己设置。切换入口不会改变家人的首页或权限。'),
          if (rows.isEmpty) const Text('暂无可代管的未绑定孩子档案'),
          for (final item in rows.keys)
            OutlinedButton(
              onPressed: () => load(ticket, edit: true, child: item),
              child: Text(item.label),
            ),
          if (child != null && before != null) ...[
            Text(
              '正在设置 · ${child.label}',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            Wrap(
              spacing: 8,
              children: [
                for (final entry in HomeEntry.values)
                  ChoiceChip(
                    label: Text(entry == HomeEntry.reading ? '阅读' : '喂养'),
                    selected: before.entry == entry,
                    onSelected: (_) => load(
                      ticket,
                      edit: true,
                      child: child,
                      expected: before,
                      entry: entry,
                    ),
                  ),
              ],
            ),
          ],
        ],
      ],
    );
  }
}

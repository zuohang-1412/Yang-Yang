import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../../../api/client.g.dart';
import '../../../api/transport.dart';
import '../../../app/design.dart';
import '../../family/presentation/elder_invitation_card.dart';
import '../../identity/data/identity_repository.dart';

const _titles = {'sleep': '睡眠', 'food': '饮食', 'bowel': '排便'};

Future<void> openBasicCare(
  BuildContext context, {
  required String familyId,
  required String ref,
  required bool elder,
  required String name,
}) => Navigator.push<void>(
  context,
  MaterialPageRoute(
    builder: (_) => BasicCarePage(
      scope: BasicCareScope(familyId: familyId, ref: ref, elder: elder),
      name: name,
    ),
  ),
);

class BasicCarePage extends ConsumerStatefulWidget {
  const BasicCarePage({super.key, required this.scope, required this.name});
  final BasicCareScope scope;
  final String name;
  @override
  ConsumerState<BasicCarePage> createState() => _BasicCareState();
}

class _BasicCareState extends ConsumerState<BasicCarePage>
    with WidgetsBindingObserver {
  final session = IdentityRepository.sessionRevision.value;
  BasicCareBoard? board;
  String? message;
  bool writing = false;
  bool foreground = true;
  int serial = 0;
  Timer? timer;
  Route<dynamic>? modal;
  bool get current =>
      mounted && session == IdentityRepository.sessionRevision.value;
  BasicCareScope get scope => widget.scope;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(_changed);
    load();
  }

  void _dismiss() {
    final r = modal;
    if (r != null && r.isActive) r.navigator?.removeRoute(r);
    modal = null;
  }

  void _changed() {
    timer?.cancel();
    serial++;
    _dismiss();
    if (mounted) {
      setState(() {
        board = null;
        message = '账号已变化，请返回后重新打开。';
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    if (foreground) {
      load();
      return;
    }
    timer?.cancel();
    serial++;
    if (mounted) {
      setState(() {
        board = null;
        writing = false;
      });
    }
    _dismiss();
  }

  @override
  void dispose() {
    timer?.cancel();
    IdentityRepository.sessionRevision.removeListener(_changed);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> load([
    Future<BasicCareBoard> Function(ApiClient, String)? change,
  ]) async {
    if (!current || !foreground || writing) return;
    timer?.cancel();
    final stamp = ++serial;
    if (change != null) setState(() => writing = true);
    try {
      final data = await ref
          .read(identityProvider)
          .authenticated<BasicCareBoard>((api, token) {
            if (!current || stamp != serial) {
              throw const ApiFailure('sign_in_required');
            }
            return change == null
                ? api.basicCare(scope, token)
                : change(api, token);
          });
      if (!current || stamp != serial) return;
      if (!data.enabled ||
          (board != null && data.revision != board!.revision)) {
        _dismiss();
      }
      setState(() {
        board = data;
        message = null;
      });
    } catch (e) {
      if (!current || stamp != serial) return;
      _dismiss();
      setState(() {
        board = null;
        message = switch (e is ApiFailure ? e.code : '') {
          'care_disabled' => '家长已关闭日常照护。',
          'care_changed' || 'not_author' => '权限或记录已变化，请刷新后核对。',
          'care_unavailable' => '当前账号无法照护这个孩子，请返回核对亲子或长辈关系。',
          'sign_in_required' => '请重新登录后查看。',
          _ => '未能核对照护数据。请联网刷新，核对结果后再操作。',
        };
      });
    } finally {
      if (current && stamp == serial) {
        if (writing) setState(() => writing = false);
        if (foreground && board != null) {
          timer = Timer(const Duration(seconds: 5), load);
        }
      }
    }
  }

  Future<T?> _show<T>(Widget child) async {
    final result = await showDialog<T>(
      context: context,
      builder: (c) {
        modal = ModalRoute.of(c);
        return child;
      },
    );
    modal = null;
    return result;
  }

  Future<bool> _confirm(String title, String body, String ok) async =>
      await _show<bool>(
        AlertDialog(
          title: Text(title),
          content: Text(body),
          scrollable: true,
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(ok),
            ),
          ],
        ),
      ) ==
      true;
  Future<void> _toggle(BasicCareLink l) async {
    final action = l.enabled ? '关闭' : '恢复';
    final name = board!.child;
    final who = '${l.name}（${elderRoles[l.role] ?? '长辈'}）';
    if (!await _confirm(
      '$action日常照护？',
      l.enabled
          ? '$who 将不能再查看或记录$name的睡眠、饮食和排便。已有记录和亲属关系保留，不影响其他孩子。'
          : '$who 将能查看$name的日常照护记录，并可添加、修改和删除自己填写的记录。',
      '确认$action',
    )) {
      return;
    }
    if (!current || board == null) return;
    await load(
      (api, t) => api.switchBasicCare(
        BasicCareSwitch(
          familyId: scope.familyId,
          ref: scope.ref,
          elder: false,
          relationId: l.relationId,
          enabled: !l.enabled,
          revision: l.revision,
        ),
        t,
      ),
    );
  }

  Future<void> _write(
    String kind, {
    BasicCareItem? row,
    bool remove = false,
  }) async {
    final snapshot = board!;
    final title = _titles[kind]!;
    _Values? data;
    if (remove) {
      if (!await _confirm(
        '删除这条$title记录？',
        '只删除你为${snapshot.child}记录的这一条，其他家人也将看不到它。',
        '确认删除',
      )) {
        return;
      }
    } else {
      data = await _show<_Values>(
        _Editor(kind: kind, row: row, child: snapshot.child),
      );
      if (data == null) return;
    }
    if (!current ||
        board?.enabled != true ||
        board?.revision != snapshot.revision) {
      return;
    }
    final body = BasicCareChange(
      familyId: scope.familyId,
      ref: scope.ref,
      elder: scope.elder,
      action: remove
          ? 'delete'
          : row == null
          ? 'add'
          : 'edit',
      category: kind,
      note: data?.note ?? '',
      quantity: data?.quantity ?? 0,
      unit: data?.unit ?? '',
      requestId: const Uuid().v4(),
      recordId: row?.id ?? '',
      version: row?.version ?? '',
      revision: snapshot.revision,
    );
    await load((api, t) => api.changeBasicCare(body, t));
  }

  Widget _item(BasicCareItem row) {
    final when = DateTime.parse(row.occurred).toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    final amount = row.quantity == row.quantity.toInt()
        ? row.quantity.toInt().toString()
        : row.quantity.toString();
    final desc = row.category == 'bowel'
        ? row.note
        : row.quantity == 0
        ? '睡眠中'
        : '$amount ${row.unit}';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${_titles[row.category]} · $desc',
            style: Leaf.title.copyWith(fontSize: 17),
          ),
          if (row.category == 'food' && row.note.isNotEmpty) Text(row.note),
          Text(
            '${when.year}年${when.month}月${when.day}日 ${two(when.hour)}:${two(when.minute)}　记录人 · ${row.author}',
            style: Leaf.caption,
          ),
          if (row.mine)
            Wrap(
              children: [
                TextButton(
                  onPressed: writing
                      ? null
                      : () => _write(row.category, row: row),
                  child: const Text('修改'),
                ),
                TextButton(
                  onPressed: writing
                      ? null
                      : () => _write(row.category, row: row, remove: true),
                  child: const Text('删除'),
                ),
              ],
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final b = board;
    return Scaffold(
      appBar: AppBar(
        title: const Text('日常照护'),
        actions: [
          IconButton(
            tooltip: '刷新日常照护',
            onPressed: writing || !current ? null : () => load(),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 44),
          children: [
            Text(
              b?.child ?? widget.name,
              style: Leaf.title.copyWith(fontSize: 24),
            ),
            const SizedBox(height: 12),
            if (writing || (b == null && message == null))
              const LinearProgressIndicator(),
            if (message != null) ...[
              Text(message!),
              if (current)
                TextButton(onPressed: () => load(), child: const Text('重新核对')),
            ],
            if (b != null && !b.enabled)
              const Surface(
                padding: 18,
                child: Text('家长已关闭日常照护。亲属关系不变，恢复后可继续查看和记录。'),
              ),
            if (b != null && b.enabled) ...[
              if (!scope.elder) ...[
                const Section('长辈照护'),
                Surface(
                  padding: 16,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        b.links.isEmpty
                            ? '长辈确认加入后，默认可以查看和记录这个孩子的睡眠、饮食和排便。'
                            : '按长辈分别设置，只影响这个孩子。关闭后保留原记录和亲属关系。',
                        style: Leaf.caption,
                      ),
                      for (final l in b.links)
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            '${l.name} · ${elderRoles[l.role] ?? "长辈"}',
                          ),
                          subtitle: Text(
                            '邀请尾号 ${l.tail} · ${l.enabled ? "已开启" : "已关闭"}',
                          ),
                          value: l.enabled,
                          onChanged: writing ? null : (_) => _toggle(l),
                        ),
                    ],
                  ),
                ),
              ] else
                const Text(
                  '可查看和记录这个孩子的日常照护，只能修改或删除自己填写的记录。',
                  style: Leaf.caption,
                ),
              const Section('记一笔'),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final k in _titles.keys)
                    FilledButton(
                      onPressed: writing ? null : () => _write(k),
                      child: Text(_titles[k]!),
                    ),
                ],
              ),
              const Section('照护记录'),
              if (b.items.isEmpty) const Text('还没有照护记录。', style: Leaf.caption),
              for (final row in b.items) ...[
                _item(row),
                const Divider(height: 1),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

typedef _Values = ({String note, int quantity, String unit});

class _Editor extends StatefulWidget {
  const _Editor({required this.child, required this.kind, required this.row});
  final String child, kind;
  final BasicCareItem? row;
  @override
  State<_Editor> createState() => _EditorState();
}

class _EditorState extends State<_Editor> {
  late final qty = TextEditingController(
    text: widget.row?.quantity.toInt().toString() ?? '',
  );
  late final note = TextEditingController(text: widget.row?.note ?? '');
  late String unit =
      widget.row?.unit ??
      (widget.kind == 'sleep'
          ? '分钟'
          : widget.kind == 'food'
          ? '毫升'
          : '');
  String? error;
  @override
  void dispose() {
    qty.dispose();
    note.dispose();
    super.dispose();
  }

  void save() {
    final n = int.tryParse(qty.text.trim()) ?? 0;
    if (widget.kind == 'bowel'
        ? note.text.trim().isEmpty
        : n <= 0 || n > (unit == '分钟' ? 1440 : 10000)) {
      setState(
        () => error = widget.kind == 'bowel'
            ? '请填写排便情况'
            : '请输入 1 至 ${unit == "分钟" ? 1440 : 10000} 的整数',
      );
      return;
    }
    Navigator.pop(context, (quantity: n, note: note.text.trim(), unit: unit));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text('${widget.child} · ${_titles[widget.kind]}'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.kind == 'sleep')
          Text(widget.row == null ? '按现在醒来计算入睡时间。' : '修改时长会调整入睡时间，醒来时间不变。'),
        if (widget.kind == 'food')
          Wrap(
            spacing: 6,
            children: [
              for (final u in ['毫升', '克', '分钟'])
                ChoiceChip(
                  label: Text(u),
                  selected: unit == u,
                  onSelected: (_) => setState(() => unit = u),
                ),
            ],
          ),
        if (widget.kind != 'bowel')
          TextField(
            controller: qty,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              labelText: widget.kind == 'sleep' ? '睡了多久（分钟）' : '数量（$unit）',
            ),
          ),
        if (widget.kind != 'sleep')
          TextField(
            controller: note,
            maxLength: 200,
            decoration: InputDecoration(
              labelText: widget.kind == 'bowel' ? '排便情况' : '食物或备注（选填）',
            ),
          ),
        if (error != null)
          Text(
            error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(onPressed: save, child: const Text('保存记录')),
    ],
  );
}

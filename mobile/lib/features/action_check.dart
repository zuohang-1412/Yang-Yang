import 'package:yangyang/app/design.dart';

import 'action_permission.dart';

import 'package:material_ui/material_ui.dart';

enum Operation {
  calendar('个人日程变更'),
  task('家庭待办'),
  message('发消息'),
  share('分享'),
  remove('删除'),
  relation('关系'),
  permission('权限'),
  order('下单'),
  pay('支付');

  const Operation(this.title);
  final String title;
  bool get manual => this == relation || this == permission;
}

typedef Grant = (String, String?, Operation, String);
Set<Grant> fixtures(String owner, String? space) => {
  for (final op in Operation.values)
    if (!op.manual &&
        !(op == Operation.calendar && space != null ||
            op == Operation.task && space == null))
      (owner, space, op, op.sample),
  (owner, space, Operation.message, 'YY02'),
};

extension on Operation {
  String get sample => switch (this) {
    Operation.message || Operation.share => 'YY01',
    Operation.calendar => 'C01',
    Operation.task => 'T01',
    Operation.remove => 'R01',
    _ => 'O01',
  };
  String get scope => switch (this) {
    Operation.calendar => '来源：个人日程 · 将周一散步改为下方内容',
    Operation.task => '来源：本人输入 · 在当前家庭新增以下待办',
    Operation.remove => '影响范围：仅当前空间的这一条模拟记录，不涉及附件或其他记录',
    _ => '来源：本人输入',
  };
}

class ActionCheck extends StatefulWidget {
  ActionCheck({
    required this.owner,
    required this.space,
    required this.label,
    required this.lookup,
    this.grants,
  }) : super(key: ValueKey((owner, space, label)));
  final Set<Grant>? grants;
  final String owner, label;
  final String? space;
  final Future<String> Function(String?) lookup;
  @override
  State<ActionCheck> createState() => _ActionCheckState();
}

class _ActionCheckState extends State<ActionCheck> {
  late Operation op = widget.space == null
      ? Operation.calendar
      : Operation.task;
  String target = '', body = '', status = '';
  late final samples = fixtures(widget.owner, widget.space);
  bool busy = false, second = false;
  int revision = 0;
  String? evidence;
  ActionPermission? permission;
  bool queued = false;
  bool get valid => (widget.grants ?? samples).contains((
    widget.owner,
    widget.space,
    op,
    target,
  ));

  void bindPermission() {
    permission?.removeListener(invalidate);
    permission = valid
        ? ActionPermission.forGrant([
            widget.owner,
            widget.space,
            op.name,
            target,
          ])
        : null;
    permission?.addListener(invalidate);
  }

  void invalidate() => setState(reset);

  @override
  void dispose() {
    permission?.removeListener(invalidate);
    super.dispose();
  }

  void reset() {
    queued = false;
    revision++;
    busy = second = false;
    evidence = null;
    status = '';
  }

  Future<void> check(int expected) async {
    if (!mounted ||
        expected != revision ||
        busy ||
        op.manual ||
        permission?.allowed == false) {
      return;
    }
    if (evidence != null && op == Operation.remove && !second) {
      setState(() {
        second = true;
        revision++;
      });
      return;
    }
    final ticket = ++revision;
    setState(() {
      busy = true;
      status = '';
    });
    String? current;
    try {
      current = await widget.lookup(widget.space);
    } catch (_) {
      current = null;
    }
    if (!mounted || ticket != revision) return;
    setState(() {
      busy = false;
      if (!valid ||
          permission?.allowed != true ||
          current == null ||
          evidence != null && current != evidence) {
        reset();
        status = '核对失败，请检查对象、权限和空间后重新预览';
        return;
      }
      if (evidence == null) {
        evidence = current;
        return;
      }
      reset();
      status = '${op.title}已确认一次，仅模拟，未实际执行';
    });
  }

  @override
  Widget build(BuildContext context) {
    final expected = revision;
    final item = permission;
    return ExpansionTile(
      leading: const Icon(Icons.rule_rounded, color: Leaf.green),
      title: const Text('按操作确认（模拟）'),
      onExpansionChanged: (open) {
        if (!open) setState(reset);
      },
      maintainState: true,
      children: [
        const Text('仅用虚构内容演练，不写入、不外发、不交易。', style: Leaf.caption),
        Wrap(
          children: [
            for (final item in Operation.values)
              if (!(item == Operation.calendar && widget.space != null ||
                  item == Operation.task && widget.space == null))
                ChoiceChip(
                  label: Text(item.title),
                  selected: item == op,
                  onSelected: (_) => setState(() {
                    reset();
                    op = item;
                    target = body = '';
                    bindPermission();
                  }),
                ),
          ],
        ),
        if (op.manual)
          const Text('只能本人到对应页面手动修改，助手不能代办。')
        else ...[
          TextField(
            key: ValueKey((op, 1)),
            decoration: InputDecoration(
              labelText: op == Operation.message || op == Operation.share
                  ? '收件人 ID'
                  : '对象或编号',
            ),
            onChanged: (v) => setState(() {
              reset();
              target = v;
              bindPermission();
            }),
          ),
          TextField(
            key: ValueKey((op, 2)),
            decoration: const InputDecoration(labelText: '正文或操作详情'),
            onChanged: (v) => setState(() {
              reset();
              body = v;
            }),
          ),
          Text('虚构对象 ID：${op.sample}${op == Operation.message ? '、YY02' : ''}'),
          if (item != null)
            PermissionControls(
              key: ObjectKey(item),
              item: item,
              title: '${op.title} · $target',
              verify: () async {
                await widget.lookup(widget.space);
                return valid;
              },
            ),
          if (evidence != null)
            Text(
              '本人 ${widget.owner} · ${widget.label}\n$evidence\n${op.title} · 对象：$target\n${op.scope}\n正文：$body\n模拟权限仅限本次',
            ),
          FilledButton(
            onPressed:
                item?.allowed == false ||
                    busy ||
                    target.trim().isEmpty ||
                    body.trim().isEmpty
                ? null
                : () => check(expected),
            child: Text(
              busy
                  ? '核对中…'
                  : second
                  ? '再次确认删除'
                  : evidence == null
                  ? '预览本次操作'
                  : queued
                  ? '本人确认执行排队消息'
                  : '本人确认${op.title}',
            ),
          ),
          if (evidence != null)
            TextButton(
              onPressed: () => setState(reset),
              child: const Text('取消本次确认'),
            ),
          if (evidence != null && op == Operation.message && !busy)
            if (queued)
              const Text('已排队，等待本人确认，离开或停止授权即取消')
            else
              TextButton(
                onPressed: () {
                  if (mounted &&
                      expected == revision &&
                      item?.allowed == true) {
                    setState(() {
                      revision++;
                      queued = true;
                    });
                  }
                },
                child: const Text('排队待确认'),
              ),
          if (status.isNotEmpty) Text(status),
        ],
      ],
    );
  }
}

class PermissionControls extends StatefulWidget {
  const PermissionControls({
    required this.item,
    required this.title,
    required this.verify,
    super.key,
  });
  final ActionPermission item;
  final String title;
  final Future<bool> Function() verify;
  @override
  State<PermissionControls> createState() => _PermissionControlsState();
}

class _PermissionControlsState extends State<PermissionControls> {
  bool busy = false, denied = false;
  Future<void> restore(int expected) async {
    final item = widget.item;
    if (busy ||
        expected != item.version ||
        item.allowed ||
        item.failed ||
        item.pending) {
      return;
    }
    setState(() {
      busy = true;
      denied = false;
    });
    bool ok = false;
    try {
      ok = await widget.verify();
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    if (ok && expected == item.version) await item.change('有效');
    if (mounted) {
      setState(() {
        busy = false;
        denied = !ok;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final title = widget.title;
    return ListenableBuilder(
      listenable: item,
      builder: (context, child) {
        final expected = item.version;
        return Column(
          children: [
            if (denied) const Text('恢复核对失败，请重新检查权限'),

            Text(
              '本机 · $title · ${item.failed
                  ? "存储异常，已阻止操作"
                  : item.pending
                  ? "同步中"
                  : item.state}',
            ),
            if (item.deadline != null) Text('到期时间 ${item.deadline}'),
            if (!item.pending && !item.failed)
              Wrap(
                children: [
                  if (item.allowed) ...[
                    TextButton(
                      onPressed: () {
                        if (mounted && item.version == expected) {
                          item.change('已暂停');
                        }
                      },
                      child: const Text('暂停授权'),
                    ),
                    TextButton(
                      onPressed: () {
                        if (mounted && item.version == expected) {
                          item.change(
                            '有效',
                            duration: const Duration(minutes: 1),
                          );
                        }
                      },
                      child: const Text('限时一分钟'),
                    ),
                  ],
                  if (item.state != '已撤回')
                    TextButton(
                      onPressed: () {
                        if (mounted && item.version == expected) {
                          item.change('已撤回');
                        }
                      },
                      child: const Text('撤回授权'),
                    ),
                  if (!item.allowed)
                    TextButton(
                      onPressed: busy ? null : () => restore(expected),
                      child: const Text('重核并重新授权'),
                    ),
                ],
              ),
            if (item.history.isNotEmpty)
              ExpansionTile(
                key: ObjectKey(item),
                title: const Text('授权历史'),
                children: [for (final event in item.history) Text(event)],
              ),
          ],
        );
      },
    );
  }
}

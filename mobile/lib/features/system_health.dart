import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../api/transport.dart';
import 'identity/data/identity_repository.dart';
import 'system_sample.dart';

class SystemHealth extends StatefulWidget {
  const SystemHealth(this.repo, this.owner, {super.key});
  final IdentityRepository repo;
  final String owner;
  @override
  State<SystemHealth> createState() => _SystemHealthState();
}

class _SystemHealthState extends State<SystemHealth>
    with WidgetsBindingObserver {
  static const channel = MethodChannel('yangyang/system-health');
  final revision = IdentityRepository.sessionRevision.value;
  final signals = Listenable.merge([
    IdentityRepository.sessionRevision,
    IdentityRepository.receiptScope,
  ]);
  final input = TextEditingController();
  String category = '体重', message = '', raw = '[]';
  bool warning = false;
  bool confirmed = false, locked = false, busy = false, available = false;
  List<SystemSample> rows = [], pending = [];
  int epoch = 0;
  @override
  void initState() {
    super.initState();
    signals.addListener(lock);
    WidgetsBinding.instance.addObserver(this);
    run('open');
  }

  void lock() {
    epoch++;
    input.clear();
    setState(() {
      locked = true;
      pending = [];
      rows = [];
      raw = '[]';
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) lock();
  }

  @override
  void dispose() {
    signals.removeListener(lock);
    WidgetsBinding.instance.removeObserver(this);
    input.dispose();
    super.dispose();
  }

  Future<void> run(String action, [SystemSample? sample]) async {
    if (locked || busy) return;
    final n = ++epoch;
    bool active() => mounted && !locked && epoch == n;
    setState(() {
      busy = true;
      warning = false;
      message = '';
      if (sample == null) pending = [];
    });
    try {
      final repo = widget.repo;
      final owner = widget.owner;
      final before = await repo.systemSamples(
        owner,
        revision,
        active,
        bind: action == 'bind',
        useSystem:
            action == 'authorize' ||
            action == 'read' ||
            (sample != null && sample.source != '手记'),
        release: action == 'release',
      );
      if (!active()) return;
      if (action == 'open') {
        raw = before;
        rows = [for (final r in jsonDecode(raw)) SystemSample.from(r)];
        available = await channel.invokeMethod<bool>('available') ?? false;
      } else if (before != raw) {
        lock();
      } else if (action == 'bind') {
        confirmed = true;
        message = '已确认本人设备，请按类别申请权限';
      } else if (action == 'release') {
        confirmed = false;
        warning = false;
        message = '已解除本机关联，历史记录仍归原账号';
      } else if (action == 'authorize') {
        final ok = await channel.invokeMethod<bool>('authorize', category);
        if (ok != true) {
          message = '未完成授权，可继续手记';
          return;
        }
        if (active()) message = '请点读取核对可见记录';
      } else if (action == 'read') {
        final data = await channel.invokeListMethod<dynamic>('read', category);
        if (!active()) return;
        final candidates = <SystemSample>[];
        for (final row in data ?? []) {
          final s = SystemSample.from(row);
          if (s.category != category || s.source == '手记') {
            throw const FormatException();
          }
          if (s.review(rows) != Review.skip &&
              s.review(candidates) != Review.skip) {
            candidates.removeWhere(s.same);
            candidates.add(s);
          }
        }
        pending = candidates;
        message = pending.isNotEmpty
            ? '请逐条核对'
            : data == null || data.isEmpty
            ? '未读到数据，可能未授权或没有记录'
            : '没有新增或更新';
      } else if (sample != null) {
        if (sample.source != '手记') {
          final data = await channel.invokeListMethod<dynamic>(
            'read',
            category,
          );
          if (!active()) return;
          if (data == null ||
              !data.any(
                (r) =>
                    jsonEncode(SystemSample.from(r).json) ==
                    jsonEncode(sample.json),
              )) {
            pending = [];
            message = '来源或权限变化，请重新读取';
            return;
          }
        }
        final next = sample.stamp().apply(rows);
        final saved = await repo.systemSamples(
          owner,
          revision,
          active,
          expected: raw,
          next: jsonEncode(next.map((s) => s.json).toList()),
        );
        if (!active()) return;
        raw = saved;
        rows = next;
        pending.remove(sample);
        input.clear();
        message = '已保存在本机';
      } else {
        final value = double.tryParse(input.text.trim());
        if (value == null ||
            !value.isFinite ||
            value <= 0 ||
            (category == '步数' && value % 1 != 0)) {
          message = '请填写正数，步数需为整数';
          return;
        }
        final now = DateTime.now().millisecondsSinceEpoch;
        pending = [
          SystemSample(category, '手记', const Uuid().v4(), now, value, now),
        ];
      }
    } catch (e) {
      if (active()) {
        pending = [];
        warning = false;
        message = e is ApiFailure && e.code == 'still_authorized'
            ? '无法确认全部撤权，已保留关联。Android 请先在健康连接撤销全部权限，iOS 使用后无法核实读权。'
            : e is ApiFailure && e.code == 'device_bound'
            ? '本机系统健康已绑定其他账号，仅可手记'
            : '无法核对，请检查权限或返回重试，仍可手记';
      }
    } finally {
      if (active()) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  String label(SystemSample s) =>
      '${s.source} · ${s.value} ${s.unit}\n${DateTime.fromMillisecondsSinceEpoch(s.time)}\n版本 ${s.version}${s.recorded == 0 ? '' : ' · 保存 ${DateTime.fromMillisecondsSinceEpoch(s.recorded)}'}';
  @override
  Widget build(BuildContext context) {
    final s = pending.firstOrNull;
    return Scaffold(
      appBar: AppBar(title: const Text('核对系统健康记录')),
      body: locked
          ? const Center(child: Text('页面已锁定，授权后请返回重开'))
          : SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '本人 · ${widget.owner}。仅保存在本机，不共享。仅在本人设备绑定。撤权不解绑。误绑请在申请或读取前解除。使用后 Android 须先撤销全部权限，iOS 无法核实读权，暂不支持解绑。注销前请先处理。',
                  ),
                  const Text('只读近 7 天最新 50 条。到系统健康设置撤权后停止读取，已保存的副本保留。'),
                  Wrap(
                    children: [
                      for (final c in ['体重', '身高', '步数', '运动距离'])
                        ChoiceChip(
                          label: Text(c),
                          selected: category == c,
                          onSelected: busy
                              ? null
                              : (_) => setState(() {
                                  category = c;
                                  pending = [];
                                  input.clear();
                                  message = '';
                                }),
                        ),
                    ],
                  ),
                  if (available) ...[
                    if (category == '运动距离')
                      const Text('Apple 仅读步行与跑步距离。运动记录按起点展示，不汇总。'),
                    if (!confirmed)
                      OutlinedButton(
                        onPressed: busy ? null : () => run('bind'),
                        child: const Text('确认本人设备与账号绑定'),
                      ),
                    if (confirmed) ...[
                      if (warning)
                        const Text('请先在系统设置撤销全部健康权限。解除后其他账号可以申请关联，已保存记录不转移。'),
                      TextButton(
                        onPressed: busy
                            ? null
                            : () {
                                if (warning) {
                                  run('release');
                                } else {
                                  setState(() {
                                    warning = true;
                                    pending = [];
                                  });
                                }
                              },
                        child: Text(warning ? '确认解除本机关联' : '解除本机关联'),
                      ),
                      if (warning)
                        TextButton(
                          onPressed: busy
                              ? null
                              : () => setState(() => warning = false),
                          child: const Text('取消解除'),
                        ),
                    ],
                    OutlinedButton(
                      onPressed: busy || !confirmed
                          ? null
                          : () => run('authorize'),
                      child: Text('申请读取$category'),
                    ),
                    OutlinedButton(
                      onPressed: busy || !confirmed ? null : () => run('read'),
                      child: Text('读取$category'),
                    ),
                  ] else if (!busy)
                    const Text('系统健康不可用，可继续手记'),
                  TextField(
                    controller: input,
                    enabled: !busy,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: InputDecoration(
                      labelText: '$category（${unitFor(category)}）',
                    ),
                  ),
                  OutlinedButton(
                    onPressed: busy ? null : () => run('manual'),
                    child: const Text('核对手记'),
                  ),
                  Text(message),
                  if (s != null) ...[
                    Text('待核对 ${pending.length} 条\n${label(s)}'),
                    for (final old in rows.where(s.same))
                      Text('更新将替换原值 · ${label(old)}'),
                    for (final old in rows.where(s.near))
                      Text('不同来源，时间相近 · ${label(old)}'),
                    FilledButton(
                      onPressed: busy ? null : () => run('save', s),
                      child: Text(
                        s.review(rows) == Review.confirm
                            ? '确认是不同记录并保存'
                            : s.review(rows) == Review.update
                            ? '确认更新'
                            : '确认保存',
                      ),
                    ),
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => setState(() => pending.removeAt(0)),
                      child: const Text('跳过'),
                    ),
                  ],
                  const Divider(),
                  for (final row in rows.where((r) => r.category == category))
                    Text(label(row)),
                ],
              ),
            ),
    );
  }
}

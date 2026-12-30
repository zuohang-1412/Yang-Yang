import 'package:flutter_riverpod/flutter_riverpod.dart' show Consumer;

import 'parenting.dart';
import "food_guidance.dart";
import "knowledge.dart";
import 'health_trends.dart';
import 'system_health.dart';
import 'health_timeline.dart';

import 'package:uuid/uuid.dart';
import 'package:share_plus/share_plus.dart';
import 'package:path_provider/path_provider.dart';

import 'cycle_privacy.dart' show deliverCycle, cycleRecovery;
import 'health_export.dart' show healthDelivery;

import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../api/client.g.dart';
import 'identity/data/identity_repository.dart';

class HealthProfiles extends StatefulWidget {
  const HealthProfiles(this.me, this.repo, {super.key});
  final String me;
  final IdentityRepository repo;
  @override
  State<HealthProfiles> createState() => _HealthProfilesState();
}

class _HealthProfilesState extends State<HealthProfiles>
    with WidgetsBindingObserver {
  final signals = Listenable.merge([
    IdentityRepository.sessionRevision,
    IdentityRepository.receiptScope,
  ]);
  final target = TextEditingController(),
      recipient = TextEditingController(),
      minutes = TextEditingController(text: '60'),
      value = TextEditingController(),
      unit = TextEditingController();
  String category = '血压', right = '查看', message = '', mode = '';
  int generation = 0;
  bool locked = false, busy = false;
  HealthResult? result;
  Timer? poll, expiry;
  HealthRequest? pending;
  String writeId() {
    final old = pending;
    if (old != null &&
        old.owner == owner &&
        old.category == category &&
        old.value == value.text &&
        old.unit == unit.text) {
      return old.requestId;
    }
    return const Uuid().v4();
  }

  String get owner =>
      target.text.trim().isEmpty ? widget.me : target.text.trim();

  @override
  void initState() {
    super.initState();
    signals.addListener(lock);
    WidgetsBinding.instance.addObserver(this);
  }

  void clear() {
    generation++;
    poll?.cancel();
    expiry?.cancel();
    result = null;
    message = '';
    busy = false;
    mode = '';
  }

  void lock() {
    setState(() {
      clear();
      pending = null;
      locked = true;
      for (final c in [target, recipient, minutes, value, unit]) {
        c.clear();
      }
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
    clear();
    for (final c in [target, recipient, minutes, value, unit]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> run(
    String action, {
    bool revoke = false,
    bool refresh = false,
  }) async {
    if (locked || busy) return;
    if (!refresh) {
      setState(() {
        clear();
        busy = true;
      });
    }
    final stamp = generation;
    final grant = action == '授权';
    final duration = int.tryParse(minutes.text);
    if (grant &&
        !revoke &&
        (duration == null || duration < 1 || duration > 525600)) {
      setState(() {
        busy = false;
        message = '请填写 1 至 525600 分钟';
      });
      return;
    }
    final req = HealthRequest(
      owner: owner,
      category: category,
      action: action,
      requestId: action == "代记" ? writeId() : "",
      recipient: grant ? recipient.text.trim() : '',
      right: grant ? right : '',
      minutes: grant && !revoke ? duration! : 0,
      value: action == '代记' ? value.text : '',
      unit: action == '代记' ? unit.text : '',
    );
    if (action == "代记") pending = req;
    Future<HealthResult> fetch() => widget.repo
        .authenticated((api, token) => api.healthProfile(req, token))
        .timeout(const Duration(seconds: 4));
    try {
      var data = await fetch();
      if (stamp != generation) return;
      // Never reveal a delayed external read until a fresh check succeeds.
      if (data.until.isNotEmpty && action != '代记' && !refresh) {
        data = await fetch();
      }
      if (stamp != generation) return;
      if (data.until.isNotEmpty && action != '代记') {
        final left = DateTime.parse(data.until).difference(DateTime.now());
        if (left <= Duration.zero) throw const FormatException();
        expiry?.cancel();
        expiry = Timer(left, deny);
        poll = Timer(
          const Duration(seconds: 2),
          () => run(action, refresh: true),
        );
      }
      setState(() {
        busy = false;
        if (refresh && action != '查看' && output(result!) != output(data)) {
          clear();
          message = '记录有变化，请重新预览';
          return;
        }
        result = data;
        mode = action;
        if (action == '代记') {
          pending = null;
          value.clear();
          unit.clear();
          message = '手记已保存';
        }
        if (grant) message = revoke ? '已撤回' : '已更新授权';
      });
    } catch (_) {
      if (stamp == generation) deny();
    }
  }

  String output(HealthResult data) => jsonEncode([
    for (final e in data.items)
      {
        '类别': category,
        '原值': e.value,
        if (e.unit.isNotEmpty) '单位': e.unit,
        '来源': e.source,
        '记录时间': e.recorded,
      },
  ]);

  Future<void> confirm() async {
    if (busy || locked || result == null) return;
    final action = mode, expected = output(result!), until = result!.until;
    final req = HealthRequest(owner: owner, category: category, action: action);
    setState(() {
      clear();
      busy = true;
    });
    final stamp = generation;
    bool live() =>
        stamp == generation &&
        (until.isEmpty || DateTime.parse(until).isAfter(DateTime.now()));
    Future<bool> valid() async {
      if (!live()) return false;
      final fresh = await widget.repo
          .authenticated((api, t) => api.healthProfile(req, t))
          .timeout(const Duration(seconds: 4));
      return live() && fresh.until == until && output(fresh) == expected;
    }

    Future<ShareResult> handoff([XFile? file]) {
      if (!live() || !mounted) throw StateError('scope');
      final box = context.findRenderObject() as RenderBox;
      return (healthDelivery ?? SharePlus.instance.share)(
        ShareParams(
          files: file == null ? null : [file],
          text: file == null ? expected : null,
          sharePositionOrigin: box.localToGlobal(Offset.zero) & box.size,
        ),
      );
    }

    try {
      if (!await valid()) throw StateError('preview');
      final ShareResultStatus status;
      if (action == '导出') {
        if (!await cycleRecovery) throw StateError('cache');
        status = await deliverCycle(
          await getTemporaryDirectory(),
          expected,
          valid,
          (f) => handoff(XFile(f.path)),
        );
      } else {
        if (!await valid()) throw StateError('permission');
        status = (await handoff()).status;
      }
      if (live()) {
        setState(() {
          busy = false;
          message = status == ShareResultStatus.dismissed
              ? '已取消$action'
              : '请在系统中核对结果';
        });
      }
    } catch (_) {
      if (stamp == generation) {
        setState(() {
          busy = false;
          message = '交接中止，请核对权限并重新预览';
        });
      }
    }
  }

  void deny() => setState(() {
    clear();
    message = pending == null
        ? '无法核实权限或输入，请联网核对后重试。'
        : '无法核实手记结果。保留原文在本页重试可避免重复，修改后将作为新手记。';
  });

  Widget field(TextEditingController c, String label, {bool reset = false}) =>
      TextField(
        controller: c,
        readOnly: busy,
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        decoration: InputDecoration(labelText: label),
        onChanged: reset
            ? (_) => setState(() {
                clear();
                value.clear();
                unit.clear();
              })
            : null,
      );
  Widget button(String text, VoidCallback tap) =>
      OutlinedButton(onPressed: busy ? null : tap, child: Text(text));
  @override
  Widget build(BuildContext context) {
    final data = result;
    return Scaffold(
      appBar: AppBar(title: const Text('按人管理健康档案')),
      body: locked
          ? const Center(child: Text('档案已锁定，请返回重开'))
          : SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('本人 · ${widget.me}'),
                  field(target, '他人完整秧秧 ID，留空为本人', reset: true),
                  if (owner == widget.me)
                    button('核对系统健康记录', () {
                      setState(clear);
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => SystemHealth(widget.repo, widget.me),
                        ),
                      );
                    }),
                  if (owner == widget.me)
                    button('整理健康趋势与就诊问题', () {
                      setState(clear);
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => HealthTrends(widget.repo, widget.me),
                        ),
                      );
                    }),
                  button('查育儿知识百科', () {
                    setState(clear);
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => Consumer(
                          builder: (_, ref, _) => Parenting(
                            transport: ref.watch(parentingTransport),
                          ),
                        ),
                      ),
                    );
                  }),
                  button('能不能吃', () {
                    setState(clear);
                    Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const FoodGuidance()),
                    );
                  }),
                  button("核对知识来源并纠错", () {
                    setState(clear);
                    Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const KnowledgePage()),
                    );
                  }),
                  button('查看家庭健康时间轴', () {
                    final who = owner;
                    setState(clear);
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) =>
                            HealthTimeline(widget.repo, widget.me, who),
                      ),
                    );
                  }),
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final cat in [
                        '血压',
                        '血糖',
                        '心率',
                        '过敏',
                        '视力',
                        '体检',
                        '慢病',
                      ])
                        ChoiceChip(
                          label: Text(cat),
                          selected: category == cat,
                          onSelected: busy
                              ? null
                              : (_) => setState(() {
                                  clear();
                                  category = cat;
                                  value.clear();
                                  unit.clear();
                                }),
                        ),
                    ],
                  ),
                  Text('当前档案 · $owner · $category'),
                  field(value, '原值或说明'),
                  field(unit, '原单位（文字记录可留空）'),
                  button('保存手记', () => run('代记')),
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final a in ['查看', '导出', '分享'])
                        button(a, () => run(a)),
                    ],
                  ),
                  const Text('确认后通过系统导出文件或分享文字。请核对接收方，已交付的副本无法撤回。'),
                  if (message.isNotEmpty) Text(message),
                  if (data != null && ['查看', '导出', '分享'].contains(mode)) ...[
                    if (data.items.isEmpty) const Text('该类别暂无手记'),
                    if (mode != '查看' && data.items.isNotEmpty) ...[
                      Text(mode == '导出' ? 'JSON 文件预览' : '分享文字预览'),
                      Text(output(data)),
                      button('确认$mode', confirm),
                    ] else ...[
                      for (final e in data.items)
                        ListTile(
                          title: Text('${e.value} ${e.unit}'),
                          subtitle: Text(
                            '${e.source} · ${e.author}\n${DateTime.parse(e.recorded).toLocal()}',
                          ),
                        ),
                    ],
                    button('关闭预览', () => setState(clear)),
                  ],
                  if (owner == widget.me) ...[
                    const Divider(),
                    Text('本人授权 · $category'),
                    const Text('陪诊、使用药箱或付费均不授予病历权限。每次只调整所选一项。'),
                    field(recipient, '接收人完整秧秧 ID'),
                    Wrap(
                      children: [
                        for (final a in ['查看', '代记', '导出', '分享'])
                          ChoiceChip(
                            label: Text('允许$a'),
                            selected: right == a,
                            onSelected: (_) => setState(() => right = a),
                          ),
                      ],
                    ),
                    field(minutes, '有效分钟，从提交时起'),
                    button('授予或调整', () => run('授权')),
                    button('撤回所选权限', () => run('授权', revoke: true)),
                    button('查询有效授权', () => run('权限')),
                    if (data != null && ['权限', '授权'].contains(mode)) ...[
                      if (data.grants.isEmpty) const Text('暂无有效授权'),
                      for (final g in data.grants)
                        ListTile(
                          title: Text('${g.recipient} · ${g.right}'),
                          subtitle: Text(
                            '至 ${DateTime.parse(g.until).toLocal()}',
                          ),
                          onTap: () => setState(() {
                            recipient.text = g.recipient;
                            right = g.right;
                          }),
                        ),
                    ],
                  ],
                ],
              ),
            ),
    );
  }
}

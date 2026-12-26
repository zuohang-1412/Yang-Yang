import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../api/client.g.dart';
import 'opened_medicine.dart';
import 'identity/data/identity_repository.dart';

String verifiedDay(String text) {
  final d = DateTime.tryParse(text);
  return d != null && d.year > 0 && d.toIso8601String().split('T').first == text
      ? text
      : '';
}

String expiryStatus(String expiry, DateTime localNow) {
  if (verifiedDay(expiry).isEmpty) return '日期待核对';
  // 用 UTC 表示日历上的日期，避免夏令时使相邻两天相差不足 24 小时。
  final today = DateTime.utc(localNow.year, localNow.month, localNow.day);
  final days = DateTime.parse('${expiry}T00:00:00Z').difference(today).inDays;
  if (days < 0) return '已过期';
  if (days == 0) return '今日到期';
  if (days <= 30) return '临期 · 还有 $days 天';
  return '距到期超过 30 天';
}

class BatchList extends StatefulWidget {
  const BatchList(
    this.items, {
    super.key,
    this.select,
    this.clock = DateTime.now,
  });
  final List<MedicineBatch> items;
  final ValueChanged<MedicineBatch>? select;
  final DateTime Function() clock;
  @override
  State<BatchList> createState() => _BatchListState();
}

class _BatchListState extends State<BatchList> {
  Timer? midnight;
  void schedule() {
    midnight?.cancel();
    final now = widget.clock();
    midnight = Timer(
      DateTime(now.year, now.month, now.day + 1).difference(now),
      () {
        setState(schedule);
      },
    );
  }

  @override
  void initState() {
    super.initState();
    schedule();
  }

  @override
  void didUpdateWidget(BatchList oldWidget) {
    super.didUpdateWidget(oldWidget);
    schedule();
  }

  @override
  void dispose() {
    midnight?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final now = widget.clock();
    final unique = {for (final b in widget.items) b.request: b};
    return Column(
      children: [
        const Text('按本地日期，距到期 1–30 天为临期。仅在此页提醒，请核对包装。'),
        for (final b in unique.values) ...[
          batchRow(b, status: expiryStatus(b.expiry, now)),
          if (widget.select != null && b.thousandths > 0)
            TextButton(
              onPressed: () => widget.select!(b),
              child: Text('登记出库 · 批号 ${b.lot}'),
            ),
        ],
      ],
    );
  }
}

Widget batchRow(MedicineBatch b, {String? status}) => ListTile(
  key: ValueKey(b.request),
  title: Text(['${b.name} · ${b.specification}', ?status].join('\n')),
  subtitle: Text(
    '批号 ${b.lot} · ${b.location} · ${balance(b.thousandths)}${b.unit}\n有效期至 ${b.expiry.isEmpty ? "待核对" : b.expiry}',
  ),
  isThreeLine: true,
);

String expiryCandidate(String text) {
  final lines = text
      .split('\n')
      .where((s) => RegExp(r'有效期|到期|EXP', caseSensitive: false).hasMatch(s))
      .toList();
  if (lines.length != 1) return '';
  final m = RegExp(
    r'^(?:有效期至|到期日|EXP)\s*[:：]?\s*(\d{4})[-./年](\d{2})[-./月](\d{2})日?$',
    caseSensitive: false,
  ).firstMatch(lines.single.trim());
  return m == null ? '' : verifiedDay('${m[1]}-${m[2]}-${m[3]}');
}

int medicineAmount(String text, String unit) {
  if (!RegExp(r'^\d{1,9}(?:\.\d{1,3})?$').hasMatch(text)) return 0;
  final parts = text.split('.');
  final n =
      int.parse(parts.first) * 1000 +
      (parts.length == 1 ? 0 : int.parse(parts.last.padRight(3, '0')));
  return n % 1000 == 0 || ['克', '毫升'].contains(unit) ? n : 0;
}

String balance(int n) => '${n ~/ 1000}.${(n % 1000).toString().padLeft(3, '0')}'
    .replaceFirst(RegExp(r'\.?0+$'), '');

class MedicineScreen extends ConsumerStatefulWidget {
  @visibleForTesting
  static Future<Uint8List?> Function()? testPhoto;
  MedicineScreen(this.home)
    : super(
        key: ValueKey((
          home.familyId,
          home.rosterVersion,
          IdentityRepository.sessionRevision.value,
        )),
      );
  final FamilyOverview home;
  @override
  ConsumerState<MedicineScreen> createState() => _MedicineState();
}

class _MedicineState extends ConsumerState<MedicineScreen>
    with WidgetsBindingObserver {
  final revision = IdentityRepository.sessionRevision.value;
  final fields = List.generate(6, (_) => TextEditingController());
  static const labels = ['药名', '规格', '批号', '存放位置', '入库数量', '有效期至（YYYY-MM-DD）'];
  static const channel = MethodChannel('yangyang/reminders');
  CabinetBoard? board;
  MedicineEntry? pending;
  MedicineBatch? selected;
  MedicineOutbound? outgoing;
  final quantity = TextEditingController();
  int? selectedVersion;

  bool opening = false;
  bool sharing = false;
  final device = TextEditingController();
  String? recipient;
  MedicineBatch? shareBatch;
  int epoch = 0;

  void resetShare() {
    recipient = null;
    shareBatch = null;
    device.clear();
  }

  List<Widget> accessPanel(CabinetBoard b) {
    final item = shareBatch;
    final code = device.text.trim().toLowerCase();
    return [
      Text('我的秧秧号 $actor · 本机药箱码 ${b.code}'),
      const Text('请与家人当面核对设备码。只读授权限本次登录。退出登录或家庭名单变化后需重新授权。'),
      TextButton(
        onPressed: busy ? null : () => load(),
        child: const Text('重新核对授权'),
      ),
      if (!busy || polling) ...[
        if (b.received.isEmpty) const Text('暂无获准查看的药品'),
        if (b.received.isNotEmpty)
          ReceivedBatches(
            b.received,
            names: names,
            save: (id, data) => load(indexId: id, indexData: data),
            key: ValueKey(
              (b.received.map((v) => v.item.request).toList()..sort()).join(
                ',',
              ),
            ),
          ),
      ],
      if (b.enabled) ...[
        const Divider(),
        const Text('我发出的授权 · 可随时撤回'),
        for (final grant in b.sent)
          for (final batch in b.items.where(
            (i) => i.request == grant.batch,
          )) ...[
            Text(
              '${batch.name} · 批号 ${batch.lot} → ${grant.recipient} · ${grant.code}',
            ),
            TextButton(
              onPressed: busy
                  ? null
                  : () => load(
                      withdraw: WithdrawMedicine(
                        actor: actor,
                        family: home.familyId,
                        roster: home.rosterVersion,
                        version: b.version,
                        ref: grant.ref,
                      ),
                    ),
              child: Text('撤回查看 · 批号 ${batch.lot}'),
            ),
          ],
        if (item == null)
          for (final batch in b.items)
            TextButton(
              onPressed: busy
                  ? null
                  : () => setState(() {
                      shareBatch = batch;
                      message = '';
                    }),
              child: Text(
                '授权查看 ${batch.name} · ${batch.specification} · 批号 ${batch.lot} · ${batch.location}',
              ),
            ),
        if (item != null) ...[
          batchRow(item),
          const Text('只分享这批药的包装、位置、余量和到期状态。不能出库，不含使用人、用药时间或病历。'),
          for (final m in home.members.where(
            (m) => m.relation != 'me' && m.profile.yangyangId.isNotEmpty,
          ))
            TextButton(
              onPressed: busy
                  ? null
                  : () => setState(() {
                      recipient = m.profile.yangyangId;
                      device.clear();
                    }),
              child: Text('选择 ${m.profile.nickname} · ${m.profile.yangyangId}'),
            ),
          if (recipient != null) ...[
            TextField(
              controller: device,
              enabled: !busy,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(labelText: '输入 $recipient 的本机药箱码'),
              onChanged: (_) => setState(() {}),
            ),
            FilledButton(
              onPressed: busy || !RegExp(r'^[0-9a-f]{12}$').hasMatch(code)
                  ? null
                  : () => load(
                      allow: AllowMedicine(
                        sourceCode: b.code,
                        actor: actor,
                        family: home.familyId,
                        roster: home.rosterVersion,
                        version: b.version,
                        batch: item.request,
                        recipient: recipient!,
                        code: code,
                      ),
                    ),
              child: Text('确认只读授权给 $recipient · $code'),
            ),
          ],
          TextButton(
            onPressed: busy ? null : () => setState(resetShare),
            child: const Text('取消授权操作'),
          ),
        ],
      ] else
        const Text('如需分享本人库存，请先在本机会话开启本人药箱。'),
    ];
  }

  void resetOutbound() {
    selected = null;
    selectedVersion = null;
    outgoing = null;
    quantity.clear();
  }

  void reviewOutbound() {
    final item = selected!;
    final n = medicineAmount(quantity.text.trim(), item.unit);
    setState(() {
      if (n == 0 || n > item.thousandths) {
        message = '请核对单位、精度和本批余量';
        return;
      }
      message = '';
      outgoing = MedicineOutbound(
        actor: actor,
        family: home.familyId,
        roster: home.rosterVersion,
        version: selectedVersion!,
        request: const Uuid().v4(),
        batch: item.request,
        unit: item.unit,
        before: item.thousandths,
        amount: n,
      );
    });
  }

  bool busy = false, hidden = false, scanning = false;
  String unit = '片', message = '';
  late final home = widget.home;
  late final actor = home.members
      .firstWhere((m) => m.relation == 'me')
      .profile
      .yangyangId;
  bool get valid =>
      mounted && revision == IdentityRepository.sessionRevision.value;
  late final Timer timer;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(lock);
    timer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (valid && !busy && !hidden) load(poll: true);
    });
    load();
  }

  void lock() {
    if (mounted) {
      setState(() {
        board = null;
        names = {};
        clear();
      });
    }
  }

  void clear() {
    opening = false;
    resetShare();
    resetOutbound();
    pending = null;
    for (final c in fields) {
      c.clear();
    }
    message = '';
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    setState(() => hidden = state != AppLifecycleState.resumed);
    if (hidden) {
      epoch++;
      resetShare();
      names = {};
      board = null;
    } else if (!busy && valid) {
      load();
    }
  }

  @override
  void dispose() {
    device.dispose();
    quantity.dispose();
    timer.cancel();
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(lock);
    for (final c in fields) {
      c.dispose();
    }
    super.dispose();
  }

  Map<String, Map<String, String>> names = {};
  bool polling = false;
  Future<void> load({
    bool poll = false,
    String? indexId,
    Map<String, String>? indexData,
    AllowMedicine? allow,
    WithdrawMedicine? withdraw,
    bool? enable,
    MedicineEntry? entry,
    MedicineOutbound? out,
  }) async {
    if (!valid || busy) return;
    final generation = epoch;
    final version = board?.version ?? 0;
    setState(() {
      busy = true;
      polling = poll;
    });
    try {
      final result = await ref.read(identityProvider).authenticated((api, t) {
        if (!valid) throw StateError('session');
        if (allow != null) return api.allowMedicine(allow, t);
        if (withdraw != null) return api.withdrawMedicine(withdraw, t);
        if (out != null) return api.medicineOutbound(out, t);
        if (entry != null) return api.medicineIntake(entry, t);
        if (enable != null) {
          return api.changeCabinet(
            CabinetChange(
              actor: actor,
              family: home.familyId,
              roster: home.rosterVersion,
              version: version,
              enabled: enable,
            ),
            t,
          );
        }
        final check = sharing ? api.medicineViews : api.checkCabinet;
        return check(
          CabinetKey(
            actor: actor,
            family: home.familyId,
            roster: home.rosterVersion,
          ),
          t,
        );
      });
      if (!valid || generation != epoch || hidden) return;

      if (sharing && enable == null && result.received.isNotEmpty) {
        final fresh = await ref
            .read(identityProvider)
            .openedMedicine(
              CabinetKey(
                actor: actor,
                family: home.familyId,
                roster: home.rosterVersion,
              ),
              result.version,
              revision,
              () => valid && generation == epoch && !hidden,
              received: true,
              request: indexId,
              expected: names[indexId],
              replacement: indexData,
            );
        if (!valid || generation != epoch || hidden) return;
        if (result.received.any((v) => !fresh.containsKey(v.item.request))) {
          throw StateError('授权变化');
        }
        names = fresh;
      } else {
        names = {};
      }
      setState(() {
        if (enable != null) sharing = false;
        board = result;
        if (version != result.version ||
            !result.items.any(
              (i) =>
                  i.request == shareBatch?.request &&
                  i.thousandths == shareBatch?.thousandths,
            )) {
          resetShare();
        }
        if (allow != null) message = '已授权本批只读';
        if (withdraw != null) message = '已撤回查看权限';
        if (!result.enabled ||
            entry != null ||
            result.items.any((i) => i.request == pending?.batch.request)) {
          clear();
        }
        if (selected != null &&
            (result.version != selectedVersion ||
                !result.items.any(
                  (i) =>
                      i.request == selected!.request &&
                      i.thousandths == selected!.thousandths,
                ))) {
          resetOutbound();
          message = '权限或余量已变化，请核对最新余量';
        }
        if (out != null && result.enabled) message = '已出库，未登记用药';
        if (entry != null) message = '已入库，未登记用药';
      });
    } catch (_) {
      if (valid) {
        setState(() {
          board = null;
          names = {};
          resetShare();
          message = sharing
              ? '请联网重新核对授权、设备码和成员资格'
              : selected == null
              ? '请联网重新核对权限和入库结果'
              : '请联网重新核对权限和出库结果';
        });
      }
    } finally {
      if (mounted) setState(() => busy = false);
      if (valid && !hidden && generation != epoch) await load();
    }
  }

  Future<void> scan() async {
    setState(() {
      busy = true;
      scanning = true;
    });
    try {
      final bytes =
          await (MedicineScreen.testPhoto?.call() ??
              channel.invokeMethod<Uint8List>('journalPhoto'));
      if (!valid || bytes == null) return;
      fields.last.clear();
      final raw = await channel
          .invokeMethod<String>('receiptOCR', bytes)
          .timeout(const Duration(seconds: 30));
      if (!valid) return;
      fields.last.text = expiryCandidate(raw ?? '');
      message = fields.last.text.isEmpty ? '日期待核对，可手填' : '请对照包装核对日期';
    } catch (_) {
      message = '识别不可用，请手填';
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          scanning = false;
        });
        await load();
      }
    }
  }

  void confirm() {
    if (pending != null) {
      load(entry: pending);
      return;
    }
    final v = fields.map((c) => c.text.trim()).toList();
    final n = medicineAmount(v[4], unit);
    if (n == 0 || v.take(4).any((s) => s.isEmpty)) {
      setState(() => message = '请补全包装信息并核对数量和单位');
      return;
    }
    setState(() {
      pending = MedicineEntry(
        actor: actor,
        family: home.familyId,
        roster: home.rosterVersion,
        version: board!.version,
        batch: MedicineBatch(
          request: const Uuid().v4(),
          name: v[0],
          specification: v[1],
          lot: v[2],
          location: v[3],
          unit: unit,
          thousandths: n,
          expiry: verifiedDay(v.last),
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(identityProvider);
    final b = board;
    return Scaffold(
      appBar: AppBar(title: const Text('核对药盒入库')),
      body: hidden || !valid
          ? const SizedBox.shrink()
          : ListView(
              scrollCacheExtent: const ScrollCacheExtent.pixels(1400),
              padding: const EdgeInsets.all(16),
              children: [
                Text('${home.name} · 本人库存按批授权，照片仅在本机识别'),
                if (message.isNotEmpty) Text(message),
                if (b == null)
                  TextButton(
                    onPressed: busy ? null : () => load(),
                    child: Text(busy ? '核对中' : '重新核对'),
                  )
                else ...[
                  TextButton(
                    onPressed: busy ? null : () => load(enable: !b.enabled),
                    child: Text(b.enabled ? '撤销本会话药箱权限' : '授权本会话查看和登记本人药箱'),
                  ),
                  if (!opening && selected == null && pending == null)
                    TextButton(
                      onPressed: busy
                          ? null
                          : () {
                              setState(() {
                                sharing = !sharing;
                                resetShare();
                                message = '';
                              });
                              load();
                            },
                      child: Text(sharing ? '返回本人药箱' : '单独授权药箱'),
                    ),
                  if (sharing)
                    ...accessPanel(b)
                  else if (b.enabled) ...[
                    if (opening)
                      OpenedMedicine(
                        key: ValueKey(b.version),
                        scope: CabinetKey(
                          actor: actor,
                          family: home.familyId,
                          roster: home.rosterVersion,
                        ),
                        board: b,
                        exit: () => setState(() => opening = false),
                      )
                    else if (selected case final item?) ...[
                      BatchList([item]),
                      Text('本批余量 ${balance(item.thousandths)}${item.unit}'),
                      const Text('只扣本批库存，不登记用药。克和毫升最多三位小数，其他单位填整数。'),
                      if (outgoing case final out?) ...[
                        Text(
                          '领走 ${balance(out.amount)}${item.unit}，剩余 ${balance(out.before - out.amount)}${item.unit}',
                        ),
                        FilledButton(
                          onPressed: busy ? null : () => load(out: out),
                          child: const Text('确认出库'),
                        ),
                      ] else ...[
                        TextField(
                          controller: quantity,
                          decoration: InputDecoration(
                            labelText: '出库数量（${item.unit}）',
                          ),
                        ),
                        FilledButton(
                          onPressed: busy ? null : reviewOutbound,
                          child: const Text('核对出库信息'),
                        ),
                      ],
                      TextButton(
                        onPressed: busy
                            ? null
                            : () => setState(() {
                                resetOutbound();
                                message = '';
                              }),
                        child: const Text('取消出库'),
                      ),
                    ] else ...[
                      if (pending == null) ...[
                        TextButton(
                          onPressed: busy
                              ? null
                              : () => setState(() {
                                  opening = true;
                                  message = '';
                                }),
                          child: const Text('开封药品核对'),
                        ),
                        OutlinedButton(
                          onPressed: busy ? null : scan,
                          child: const Text('选择药盒照片识别有效期'),
                        ),
                        for (var i = 0; i < fields.length; i++)
                          TextField(
                            controller: fields[i],
                            enabled: !scanning,
                            decoration: InputDecoration(labelText: labels[i]),
                          ),
                        DropdownButton<String>(
                          value: unit,
                          items: [
                            for (final u in [
                              '片',
                              '粒',
                              '袋',
                              '支',
                              '瓶',
                              '盒',
                              '克',
                              '毫升',
                            ])
                              DropdownMenuItem(value: u, child: Text(u)),
                          ],
                          onChanged: (u) => setState(() => unit = u!),
                        ),
                        const Text('克和毫升最多三位小数，其他单位填整数。日期为空或无效时保留待核对。'),
                      ] else
                        batchRow(pending!.batch),
                      FilledButton(
                        onPressed: busy ? null : confirm,
                        child: Text(pending == null ? '核对入库信息' : '确认入库'),
                      ),
                      TextButton(
                        onPressed: busy ? null : () => setState(clear),
                        child: const Text('取消'),
                      ),
                      const Divider(),
                      const Text('入库批次与余量'),
                      BatchList(
                        b.items,
                        select: busy || pending != null
                            ? null
                            : (item) => setState(() {
                                selected = item;
                                selectedVersion = b.version;
                                message = '';
                              }),
                      ),
                    ],
                  ],
                ],
              ],
            ),
    );
  }
}

class ReceivedBatches extends StatefulWidget {
  const ReceivedBatches(
    this.views, {
    required this.names,
    required this.save,
    super.key,
  });
  final Map<String, Map<String, String>> names;
  final void Function(String, Map<String, String>) save;
  final List<ReceivedMedicine> views;
  @override
  State<ReceivedBatches> createState() => _ReceivedBatchesState();
}

class _ReceivedBatchesState extends State<ReceivedBatches> {
  String query = '';
  String? editing;
  final english = TextEditingController(), alias = TextEditingController();
  @override
  void dispose() {
    english.dispose();
    alias.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final matches = widget.views.where(
      (v) => matchesMedicine(
        v.item.name,
        v.item.lot,
        widget.names[v.item.request] ?? const {},
        query,
      ),
    );
    return Column(
      children: [
        TextField(
          autocorrect: false,
          enableSuggestions: false,
          decoration: const InputDecoration(labelText: '在获准批次中查药名或批号'),
          onChanged: (value) => setState(() => query = value.trim()),
        ),
        const Text('按药名、批号或本机英文名、别名查找。检索名仅限本次授权，不修改对方批次。'),
        Text('获准批次中找到 ${matches.length} 批'),
        for (final v in matches) ...[
          Text('来自 ${v.sender} · 只读'),
          BatchList([v.item]),
          if (widget.names[v.item.request]?.values.any((s) => s.isNotEmpty) ??
              false)
            Text(
              widget.names[v.item.request]!.values
                  .where((s) => s.isNotEmpty)
                  .join(' · '),
            ),
          if (editing == v.item.request) ...[
            TextField(
              key: const ValueKey('shared-en'),
              controller: english,
              autocorrect: false,
              enableSuggestions: false,
              maxLength: 120,
              decoration: const InputDecoration(labelText: '本机英文名'),
            ),
            TextField(
              key: const ValueKey('shared-alias'),
              controller: alias,
              autocorrect: false,
              enableSuggestions: false,
              maxLength: 120,
              decoration: const InputDecoration(labelText: '本机别名'),
            ),
            TextButton(
              onPressed: () => widget.save(v.item.request, {
                '英文名': english.text.trim(),
                '别名': alias.text.trim(),
              }),
              child: const Text('只保存本机检索名'),
            ),
          ] else
            TextButton(
              onPressed: () => setState(() {
                editing = v.item.request;
                english.text = widget.names[editing]?['英文名'] ?? '';
                alias.text = widget.names[editing]?['别名'] ?? '';
              }),
              child: Text('本机检索名 · ${v.item.lot}'),
            ),
        ],
      ],
    );
  }
}

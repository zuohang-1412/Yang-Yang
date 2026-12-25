import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../api/client.g.dart';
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
  const MedicineScreen(this.home, {super.key});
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
      if (valid && !busy && !hidden) load();
    });
    load();
  }

  void lock() {
    if (mounted) {
      setState(() {
        board = null;
        clear();
      });
    }
  }

  void clear() {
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
      board = null;
    } else if (!busy && valid) {
      load();
    }
  }

  @override
  void dispose() {
    quantity.dispose();
    timer.cancel();
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(lock);
    for (final c in fields) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> load({
    bool? enable,
    MedicineEntry? entry,
    MedicineOutbound? out,
  }) async {
    if (!valid || busy) return;
    final version = board?.version ?? 0;
    setState(() => busy = true);
    try {
      final result = await ref.read(identityProvider).authenticated((api, t) {
        if (!valid) throw StateError('session');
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
        return api.checkCabinet(
          CabinetKey(
            actor: actor,
            family: home.familyId,
            roster: home.rosterVersion,
          ),
          t,
        );
      });
      if (!valid) return;
      setState(() {
        board = result;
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
          message = selected == null ? '请联网重新核对权限和入库结果' : '请联网重新核对权限和出库结果';
        });
      }
    } finally {
      if (mounted) setState(() => busy = false);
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
                Text('${home.name} · 仅本人可见，照片仅在本机识别'),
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
                  if (b.enabled) ...[
                    if (selected case final item?) ...[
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

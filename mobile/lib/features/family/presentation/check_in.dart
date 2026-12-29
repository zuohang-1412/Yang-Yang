import 'dart:async';

import 'package:uuid/uuid.dart';

import '../../reminders.dart' show alerts;

import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../../../app/design.dart';
import '../../../api/transport.dart';
import '../../identity/data/identity_repository.dart';

class CheckInPage extends StatefulWidget {
  const CheckInPage(this.family, this.partner, this.repo, {super.key});
  final String family;
  final Profile partner;
  final IdentityRepository repo;
  @override
  State<CheckInPage> createState() => _CheckInState();
}

class _CheckInState extends State<CheckInPage> with WidgetsBindingObserver {
  final session = IdentityRepository.sessionRevision.value;
  CheckInBoard? board;
  String? relation;

  Timer? timer;
  int epoch = 0;

  bool busy = false, foreground = true, choosing = false, locating = false;
  String point = '', notice = '';
  CheckInEdit? retry;
  Timer? expiry;
  Timer? previewExpiry;
  String? uncertain;
  bool get active =>
      mounted &&
      foreground &&
      session == IdentityRepository.sessionRevision.value;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(clear);
    load();
  }

  @override
  void dispose() {
    timer?.cancel();
    expiry?.cancel();
    previewExpiry?.cancel();
    IdentityRepository.sessionRevision.removeListener(clear);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void clear() {
    epoch++;
    previewExpiry?.cancel();
    uncertain = null;
    timer?.cancel();
    expiry?.cancel();
    setState(() {
      board = null;
      retry = null;
      busy = choosing = locating = false;
      point = notice = '';
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive && locating) {
      setState(() => board = null);
      return;
    }
    foreground = state == AppLifecycleState.resumed;
    if (!foreground) {
      clear();
    } else if (!locating) {
      load();
    }
  }

  Future<void> locate() async {
    final stamp = ++epoch;
    timer?.cancel();
    expiry?.cancel();
    setState(() {
      board = null;
      locating = true;
      choosing = false;
    });
    List<double>? values;
    try {
      values = await alerts.invokeListMethod<double>('onePoint');
    } catch (_) {}
    if (!active || stamp != epoch) return;
    locating = false;
    preview(values);
    await load();
  }

  void preview(List<double>? values) {
    previewExpiry?.cancel();
    if (values != null) {
      previewExpiry = Timer(const Duration(minutes: 1), () {
        if (!mounted || point.isEmpty) return;
        setState(() {
          point = '';
          notice = '位置预览已过期，请重新选择。';
        });
      });
    }
    setState(() {
      choosing = false;
      point = values == null
          ? ''
          : values.map((v) => v.toStringAsFixed(4)).join(',');
      notice = point.isEmpty ? '未获位置，仍可直接报平安。' : '';
    });
  }

  Future<void> load({
    String action = 'read',
    String kind = 'arrival',
    String? ticket,
    bool poll = false,
    CheckInEdit? again,
  }) async {
    if (!active || busy || locating) return;
    final stamp = ++epoch;
    bool valid() => active && epoch == stamp;
    timer?.cancel();
    CheckInEdit? sent = again;
    final selected = action == 'send' ? point : '';
    if (action == 'send') {
      previewExpiry?.cancel();
      point = '';
    }
    final watch = Stopwatch()..start();
    setState(() {
      busy = true;
      if (!poll) board = null;
    });
    try {
      final result = await widget.repo
          .authenticated((api, token) async {
            if (!valid()) throw StateError('会话变化');
            final home = (await api.localFamilies(token)).items
                .singleWhere((h) => h.familyId == widget.family);
            final pair = await api.readWedding(
              HouseholdSelection(familyId: widget.family),
              token,
            );
            if (!valid() ||
                pair.partnerId != widget.partner.yangyangId ||
                (relation != null && relation != pair.relation)) {
              throw StateError('关系变化');
            }
            relation = pair.relation;
            final request =
                again ??
                CheckInEdit(
                  family: home.familyId,
                  member: home.member,
                  relation: pair.relation,
                  action: action,
                  kind: kind,
                  requestId: ticket ?? const Uuid().v4(),
                  point: selected,
                );
            if (request.member != home.member ||
                request.relation != pair.relation) {
              throw StateError('成员变化');
            }
            sent = request;
            return api.manualCheckIn(request, token);
          })
          .timeout(const Duration(seconds: 5));
      if (!valid()) return;
      expiry?.cancel();
      var delay = 900000;
      for (final item in result.items.where((i) => i.visible)) {
        final ms = item.remaining * 1000 - watch.elapsedMilliseconds - 1000;
        if (ms < delay) delay = ms;
      }
      setState(() {
        if (sent?.action != 'read') {
          point = notice = '';
          choosing = false;
        }
        busy = false;
        retry = null;
        uncertain = null;
        board = CheckInBoard(
          items: result.items
              .where(
                (i) =>
                    !i.visible ||
                    i.remaining * 1000 > watch.elapsedMilliseconds + 1000,
              )
              .toList(),
        );
      });
      if (delay < 900000) {
        expiry = Timer(Duration(milliseconds: delay < 1 ? 1 : delay), () {
          if (mounted) setState(() => board = null);
        });
      }
      timer = Timer(
        Duration(seconds: delay <= 0 ? 2 : 5),
        () => load(poll: true),
      );
    } catch (e) {
      if (!valid()) return;
      final network =
          e is TimeoutException || e is ApiFailure && e.code == 'network';
      final pending = uncertain;
      clear();
      if (network) {
        uncertain = pending;
        final request = sent;
        if (request != null && request.point.isNotEmpty) {
          uncertain = request.requestId;
        } else if (request != null && request.action != 'read') {
          retry = request;
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final b = board;
    Widget button(String label, VoidCallback f) =>
        OutlinedButton(onPressed: busy ? null : f, child: Text(label));
    return Scaffold(
      appBar: AppBar(title: const Text('主动报平安')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('发给${widget.partner.nickname}', style: Leaf.title),
            const Text('仅双方可见。默认不带位置，不自动报到或跟踪。位置最多共享 15 分钟，双方都能停止。'),
            if (b == null) ...[
              Text(
                locating
                    ? '正在获取一次位置'
                    : busy
                    ? '正在核对伴侣权限'
                    : uncertain != null
                    ? '带位置的消息可能已送达。已清除待发位置，核对时不会重发。'
                    : retry == null
                    ? '暂时无法核对伴侣权限'
                    : '结果未确认，请联网重试。',
              ),
              if (uncertain != null) ...[
                button('只核对送达情况', () => load()),
                button(
                  '停止这次位置共享',
                  () => load(action: 'cancel', ticket: uncertain),
                ),
              ] else if (retry != null)
                button('重试原操作', () => load(again: retry)),
              if (!busy && !locating && uncertain == null)
                button('刷新消息', () {
                  retry = null;
                  load();
                }),
            ] else ...[
              if (notice.isNotEmpty) Text(notice),
              if (point.isNotEmpty) ...[
                Text('位置预览（纬度,经度） $point'),
                button('移除位置', () => setState(() => point = '')),
              ] else if (choosing) ...[
                const Text('允许获取这一次位置用于预览？确认发送前不会分享。'),
                if (const bool.fromEnvironment('YY_FAKE_POINT')) ...[
                  button('模拟拒绝', () => preview(null)),
                  button('模拟允许一次', () => preview([0.1234, 0.5678])),
                ] else
                  button('允许获取一次', locate),
                button('不用位置', () => setState(() => choosing = false)),
              ] else
                button('附一次位置', () => setState(() => choosing = true)),
              button(
                point.isEmpty ? '我到了' : '确认位置并报到达',
                () => load(action: 'send'),
              ),
              button(
                point.isEmpty ? '我离开了' : '确认位置并报离开',
                () => load(action: 'send', kind: 'departure'),
              ),
              button('刷新消息', () => load()),
              for (final i in b.items) ...[
                const Divider(),
                Text(
                  '${i.mine ? "我" : widget.partner.nickname} · ${i.kind == "arrival" ? "已到达" : "已离开"} · ${DateTime.fromMillisecondsSinceEpoch(i.sent * 1000).toString().substring(0, 16)}',
                ),
                if (i.visible) ...[
                  Text(
                    '一次位置 ${i.point} · 约 ${(i.remaining / 60).ceil()} 分钟内结束',
                  ),
                  button(
                    '停止共享',
                    () => load(action: 'cancel', ticket: i.ticket),
                  ),
                ],
              ],
            ],
          ],
        ),
      ),
    );
  }
}

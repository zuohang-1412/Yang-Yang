import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../../../app/design.dart';
import '../../../api/transport.dart';
import '../../identity/data/identity_repository.dart';

class SeedlingPage extends StatefulWidget {
  const SeedlingPage(this.family, this.partner, this.repo, {super.key});
  final String family;
  final Profile partner;
  final IdentityRepository repo;
  @override
  State<SeedlingPage> createState() => _SeedlingState();
}

class _SeedlingState extends State<SeedlingPage> with WidgetsBindingObserver {
  final session = IdentityRepository.sessionRevision.value;
  SeedBoard? board;
  String? relation;
  bool conflict = false;
  Timer? timer;
  int epoch = 0;

  bool foreground = true, busy = false;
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

    IdentityRepository.sessionRevision.removeListener(clear);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void clear() {
    conflict = false;
    epoch++;
    timer?.cancel();

    setState(() {
      board = null;
      busy = false;
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    if (foreground) {
      load();
    } else {
      clear();
    }
  }

  Future<void> load({
    String action = "read",
    String source = "",
    bool automatic = false,
  }) async {
    if (!active || busy) return;
    timer?.cancel();
    final previous = board;

    final ticket = ++epoch;
    bool valid() => active && ticket == epoch;
    setState(() {
      busy = true;
      if (!automatic) board = null;
    });
    try {
      final result = await widget.repo
          .authenticated((api, token) async {
            if (!valid()) throw StateError('会话变化');
            final home = (await api.localFamilies(token)).items
                .singleWhere((h) => h.familyId == widget.family);
            final scope = PhotoScope(
              family: home.familyId,
              member: home.member,
            );
            final pair = await api.readWedding(
              HouseholdSelection(familyId: widget.family),
              token,
            );
            if (!valid() ||
                pair.partnerId != widget.partner.yangyangId ||
                (relation != null && relation != pair.relation)) {
              throw StateError('关系变化');
            }

            Future<SeedBoard> fetch(String operation) => api.sharedSeedling(
              SeedEdit(
                family: scope.family,
                member: scope.member,
                relation: pair.relation,
                action: operation,
                source: source,
                revision: previous?.revision ?? 0,
              ),
              token,
            );
            final next = await fetch(action);
            if (!valid() || next.relation != pair.relation) {
              throw StateError('关系变化');
            }
            // Check again before exposing private wish titles after a delayed response.
            final verified = await fetch('read');
            if (verified.relation != pair.relation) throw StateError('关系变化');
            return verified;
          })
          .timeout(const Duration(seconds: 4));
      if (!valid()) return;
      relation = result.relation;
      setState(() {
        conflict = false;
        board = result;
        busy = false;
      });
      timer = Timer(const Duration(seconds: 5), () => load(automatic: true));
    } catch (error) {
      if (valid()) {
        clear();
        conflict = error is ApiFailure && error.code == 'seedling_changed';
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final b = board;
    return Scaffold(
      appBar: AppBar(title: const Text('共同养一株苗')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          if (b == null)
            Text(
              busy
                  ? '正在核对伴侣权限'
                  : conflict
                  ? '进度已更新或选项已失效，本次更改未保存。请刷新小苗再确认。'
                  : '暂时无法核对，请联网并确认双方仍在共享。',
            )
          else ...[
            Surface(
              child: Column(
                children: [
                  Text('我们的共同封面', style: Leaf.title),
                  const SizedBox(height: 16),
                  Semantics(
                    container: true,
                    image: true,
                    label: b.decorated
                        ? '两人共享的山间小径，右上角贴着双叶新芽'
                        : '两人共享的山间小径，尚未贴上新芽',
                    child: CustomPaint(
                      size: const Size(double.infinity, 144),
                      painter: _Trail(b.decorated),
                    ),
                  ),
                  Text(b.decorated ? '新芽纪念贴纸' : '山间小径', style: Leaf.caption),
                ],
              ),
            ),
            const SizedBox(height: 20),
            if (b.earned) ...[
              Text('已解锁新芽贴纸', style: Leaf.title),
              const Text('你们都可以更换装饰。取下后贴纸仍会保留。'),
              FilledButton(
                onPressed: busy
                    ? null
                    : () => load(action: b.decorated ? 'remove' : 'decorate'),
                child: Text(b.decorated ? '取下贴纸' : '贴到共同封面'),
              ),
            ] else ...[
              Text('一起种下新芽', style: Leaf.title),
              Semantics(
                liveRegion: true,
                child: Text(
                  b.different
                      ? '两人选择不同，已分别保留。商量后可改选同一项。'
                      : b.selected.isEmpty
                      ? '你还没有选择'
                      : '你的选择已保存，等待双方确认同一项。',
                ),
              ),
              const Text('各自选中同一项，就能解锁一张贴纸。可以跳过，休息多久都不会掉级。'),
              const Text('今天的问答需双方回答并在当天选定。心愿标记完成后，请各自确认。'),
              if (b.options.isEmpty)
                const Text('还没有可选的成果。可从家庭管理打开双人问答或共同心愿清单。'),
              for (final o in b.options)
                OutlinedButton(
                  onPressed: busy || b.selected == o.source
                      ? null
                      : () => load(action: 'join', source: o.source),
                  child: Text(
                    b.selected == o.source
                        ? '已选 · ${o.label}'
                        : '确认完成 · ${o.label}',
                  ),
                ),
              if (b.selected.isNotEmpty &&
                  !b.options.any((o) => o.source == b.selected))
                const Text('之前选择的问答已结束，可另选一项。'),
              if (b.selected.isNotEmpty)
                TextButton(
                  onPressed: busy ? null : () => load(action: 'leave'),
                  child: const Text('撤销我的选择'),
                ),
            ],
          ],
          TextButton(
            onPressed: busy || !active ? null : () => load(),
            child: const Text('刷新小苗'),
          ),
        ],
      ),
    );
  }
}

class _Trail extends CustomPainter {
  const _Trail(this.decorated);
  final bool decorated;
  @override
  void paint(Canvas c, Size size) {
    final w = size.width;
    final brush = Paint();
    void fill(Path p, int color) => c.drawPath(p, brush..color = Color(color));
    void dot(double x, double y, double radius, int color) =>
        c.drawCircle(Offset(x, y), radius, brush..color = Color(color));
    c.save();
    c.clipRRect(
      RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(18)),
    );
    c.drawColor(const Color(0xffffedce), BlendMode.srcOver);
    dot(.22 * w, 43, 21, 0xffed9c64);
    fill(
      Path()
        ..moveTo(0, 84)
        ..quadraticBezierTo(.17 * w, 6, .38 * w, 68)
        ..quadraticBezierTo(.68 * w, -8, w, 65)
        ..lineTo(w, 144)
        ..lineTo(0, 144),
      0xffafc3ab,
    );
    fill(
      Path()
        ..moveTo(0, 59)
        ..cubicTo(.18 * w, 60, .45 * w, 119, w, 54)
        ..lineTo(w, 144)
        ..lineTo(0, 144),
      0xff638c78,
    );
    fill(
      Path()
        ..moveTo(0, 104)
        ..quadraticBezierTo(.5 * w, 67, w, 111)
        ..lineTo(w, 144)
        ..lineTo(0, 144),
      0xff9ebe80,
    );
    fill(
      Path()
        ..moveTo(.52 * w, 86)
        ..cubicTo(.78 * w, 98, .39 * w, 110, .62 * w, 144)
        ..lineTo(.36 * w, 144)
        ..cubicTo(.26 * w, 111, .71 * w, 103, .50 * w, 86),
      0xffffdfab,
    );
    for (final x in [.11, .16, .76, .84]) {
      dot(w * x, 120 + 14 * (x * 10 % 1), 3, 0xfffff9dc);
    }
    if (decorated) {
      c.translate(w - 52, 49);
      c.rotate(.12);
      dot(1, 3, 37, 0x33284537);
      dot(0, 0, 37, 0xffffffff);
      dot(0, 0, 33, 0xffffe5a1);
      c.drawLine(
        const Offset(0, 17),
        const Offset(0, -5),
        Paint()
          ..strokeWidth = 4
          ..color = const Color(0xff375c40),
      );
      fill(
        Path()
          ..moveTo(0, 3)
          ..quadraticBezierTo(-22, 5, -22, -14)
          ..quadraticBezierTo(-1, -16, 0, 3),
        0xff78a449,
      );
      fill(
        Path()
          ..moveTo(0, -2)
          ..quadraticBezierTo(-2, -22, 21, -21)
          ..quadraticBezierTo(22, -1, 0, -2),
        0xff36785b,
      );
      fill(
        Path()
          ..moveTo(-19, 21)
          ..quadraticBezierTo(-1, 4, 19, 21)
          ..close(),
        0xffa46242,
      );
    }
    c.restore();
  }

  @override
  bool shouldRepaint(_Trail oldDelegate) => decorated != oldDelegate.decorated;
}

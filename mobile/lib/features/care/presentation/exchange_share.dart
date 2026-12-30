import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../../expenses.dart' show money;
import '../../identity/data/identity_repository.dart';
import '../../ledger.dart';

class ExchangeShare extends ConsumerStatefulWidget {
  const ExchangeShare({super.key, required this.grant});
  final CareInvitation grant;
  @override
  ConsumerState<ExchangeShare> createState() => _Share();
}

class _Share extends ConsumerState<ExchangeShare> with WidgetsBindingObserver {
  final session = IdentityRepository.sessionRevision.value;
  bool get mine => widget.grant.direction == 'sent';
  ExchangeState? state;
  Ledger? ledger;
  Timer? timer, expiry;
  int epoch = 0;
  bool busy = false, open = false;
  String notice = '';
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(hide);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState value) {
    if (value != AppLifecycleState.resumed) hide();
  }

  void clear() {
    epoch++;
    timer?.cancel();
    expiry?.cancel();
    state = null;
    ledger = null;
    busy = false;
  }

  void hide() {
    if (mounted) setState(clear);
  }

  @override
  void dispose() {
    clear();
    IdentityRepository.sessionRevision.removeListener(hide);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> run([
    String action = 'view',
    Posting? gift,
    Posting? original,
    String missing = '',
  ]) async {
    if (!open || busy || session != IdentityRepository.sessionRevision.value) {
      return;
    }
    final book = action == 'book', note = action == 'note';
    final cmd = ExchangeCommand(
      grantId: widget.grant.grantId,
      action: action,
      revision: state?.revision ?? 0,
      giftId: gift?.id ?? missing,
      spent: book ? original!.cents : 0,
      received: book ? (ledger!.giftReceipts[original!.id]?.cents ?? 0) : 0,
      person: note ? gift!.fields[1] : '',
      occasion: note ? gift!.fields[2] : '',
      note: note ? gift!.fields[3] : '',
    );
    final repo = ref.read(identityProvider);
    if (action != 'view') hide();
    final id = ++epoch;
    timer?.cancel();
    setState(() {
      busy = true;
      notice = '';
    });
    try {
      final owner = await repo.diaryOwner();
      if (owner == null || id != epoch) throw StateError('session');
      if (await repo.amountsHidden(owner)) {
        if (mounted && id == epoch) {
          setState(() {
            clear();
            notice = '本机已遮挡金额，请先在家庭消费中解除遮挡';
          });
        }
        return;
      }
      final local = mine ? (ledger ?? await repo.ledger(owner)) : null;
      if (id != epoch) return;
      final result = await repo
          .authenticatedOwner(owner, (api, t) => api.giftExchange(cmd, t))
          .timeout(const Duration(seconds: 3));
      if (!mounted ||
          id != epoch ||
          session != IdentityRepository.sessionRevision.value) {
        return;
      }
      final remaining = DateTime.parse(result.expiresAt)
          .difference(DateTime.now());
      if (remaining <= Duration.zero) throw StateError('expired');
      expiry?.cancel();
      expiry = Timer(remaining, hide);
      setState(() {
        state = result;
        ledger = local;
        busy = false;
      });
      timer = Timer(const Duration(seconds: 2), () => run());
    } catch (_) {
      if (mounted && id == epoch) {
        setState(() {
          clear();
          notice = '未确认，重新核对权限';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = state, l = ledger;
    return ExpansionTile(
      title: const Text('礼金共享'),
      onExpansionChanged: (v) {
        open = v;
        hide();
      },
      children: [
        Text(
          '仅本次交接 · ${widget.grant.recipientName} · ${widget.grant.invitationTail}',
        ),
        if (notice.isNotEmpty) Text(notice),
        TextButton(
          onPressed: busy ? null : () => run(),
          child: const Text('核对礼金权限'),
        ),
        if (data != null && l != null) ...[
          const Text('仅分享所选家庭流水的金额快照，或姓名、场合与备注。新增回礼后需重新分享金额。'),
          for (final gift in l.gifts.values.where((g) => !g.private))
            for (final row
                in l
                    .find(gift.book, gift.account, null, 1, [], family: true)
                    .where((r) => r.id == gift.to))
              Column(
                children: [
                  Text(
                    '${gift.fields.join(" · ")} · ${row.date} ¥${money(row.cents)}',
                  ),
                  for (final scope in ['book', 'note'])
                    if (data.permissions.any(
                      (p) => p.giftId == gift.id && p.scope == scope,
                    ))
                      TextButton(
                        onPressed: busy
                            ? null
                            : () => run(
                                scope == 'book' ? 'removeBook' : 'removeNote',
                                gift,
                              ),
                        child: Text(scope == 'book' ? '撤销账本金额' : '撤销关系备注'),
                      )
                    else
                      TextButton(
                        onPressed: busy ? null : () => run(scope, gift, row),
                        child: Text(scope == 'book' ? '分享账本金额' : '分享关系备注'),
                      ),
                ],
              ),
          for (final p in data.permissions.where(
            (p) => !l.gifts.values.any((g) => g.id == p.giftId),
          ))
            TextButton(
              onPressed: busy
                  ? null
                  : () => run(
                      p.scope == 'book' ? 'removeBook' : 'removeNote',
                      null,
                      null,
                      p.giftId,
                    ),
              child: Text('撤销其他设备的${p.scope == "book" ? "金额" : "备注"}授权'),
            ),
        ] else if (data != null) ...[
          for (final b in data.books)
            Text('礼金 ¥${money(b.spent)} · 实收 ¥${money(b.received)}'),
          for (final n in data.notes)
            Text('${n.person} · ${n.occasion} · ${n.note}'),
          if (data.books.isEmpty && data.notes.isEmpty) const Text('暂无礼金授权'),
        ],
      ],
    );
  }
}

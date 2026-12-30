import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../../../api/client.g.dart';
import '../../../api/transport.dart';
import '../../expenses.dart' show expenseCents, money;
import '../../identity/data/identity_repository.dart';

class DelegatedPurchase extends ConsumerStatefulWidget {
  const DelegatedPurchase({super.key, required this.grant});
  final CareInvitation grant;
  @override
  ConsumerState<DelegatedPurchase> createState() => _Purchase();
}

class _Purchase extends ConsumerState<DelegatedPurchase> {
  final amount = TextEditingController();
  final revision = IdentityRepository.sessionRevision.value;
  PurchaseState? state;
  PurchaseCommand? retry;
  Timer? timer, expiry;
  int generation = 0;
  void hide() {
    generation++;
    timer?.cancel();
    expiry?.cancel();
    amount.clear();
    setState(() {
      state = null;
      retry = null;
      busy = false;
      hint = '请重新核实本周代买授权';
    });
  }

  bool busy = false;
  String hint = '';
  bool get current =>
      mounted && revision == IdentityRepository.sessionRevision.value;

  @override
  void dispose() {
    timer?.cancel();
    expiry?.cancel();
    amount.dispose();
    super.dispose();
  }

  Future<void> run(
    String action, {
    String entry = '',
    PurchaseCommand? again,
  }) async {
    if (!current || busy) return;
    final cents = action == 'record' ? expenseCents(amount.text) : 0;
    if (again == null && action == 'record' && (cents == null || cents <= 0)) {
      setState(() => hint = '请输入正数，最多两位小数');
      return;
    }
    final epoch = generation;
    final before = state;
    final cmd =
        again ??
        PurchaseCommand(
          grantId: widget.grant.grantId,
          requestId: const Uuid().v4(),
          action: action,
          revision: before?.revision ?? 0,
          monday: before?.monday ?? '',
          authorizationId: before?.authorizationId ?? '',
          entryId: entry,
          cents: cents ?? 0,
        );
    timer?.cancel();
    setState(() {
      busy = true;
      hint = '';
    });
    try {
      final next = await ref.read(identityProvider).purchase(cmd);
      if (!current || epoch != generation) return;
      final left = DateTime.parse(next.expiresAt).difference(DateTime.now());
      if (left <= Duration.zero) {
        hide();
        return;
      }
      expiry?.cancel();
      expiry = Timer(left, hide);
      if (cmd.action == 'record' ||
          next.authorizationId != before?.authorizationId) {
        amount.clear();
      }
      state = next;
      retry = null;
      hint = switch (next.status) {
        'pending' => '超过剩余额度，已送复核',
        'recorded' => '已记录',
        'approved' => '已批准',
        'rejected' => '已拒绝',
        _ => '',
      };
      timer = Timer(const Duration(seconds: 5), () => run('view'));
    } catch (e) {
      if (!current || epoch != generation) return;
      expiry?.cancel();
      state = null;
      amount.clear();
      if (e is ApiFailure && e.code == 'purchase_pending') {
        retry = PurchaseCommand(
          grantId: widget.grant.grantId,
          requestId: const Uuid().v4(),
          action: 'recover',
        );
        hint = '有一笔未确认操作，请先核对原请求';
        return;
      }
      retry = e is ApiFailure && e.code == 'network' && cmd.action != 'view'
          ? cmd
          : null;
      hint = retry == null ? '暂时无法核实代买授权，记录已隐藏' : '未收到回执，请重试核对同一笔';
    } finally {
      if (current && epoch == generation) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final mine = widget.grant.direction == 'sent';
    final view = state;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (view == null)
          OutlinedButton(
            onPressed: busy ? null : () => run('view', again: retry),
            child: Text(
              retry != null
                  ? '重试核对'
                  : mine
                  ? '授权限额代买'
                  : '查看代买额度',
            ),
          ),
        if (hint.isNotEmpty) Text(hint),
        if (view != null) ...[
          const Text('本周代买 · 仅记录，不付款，不共享账本'),
          Text('北京时间 ${view.monday} 周一起，至周末或交接结束，以较早者为准'),
          Text('每周 100 元 · 剩余 ${money(view.remaining)} 元'),
          if (mine && view.authorizationId.isEmpty) ...[
            Text(
              '仅授权 ${widget.grant.recipientName} · 邀请尾号 ${widget.grant.invitationTail}。换人或重授保留已用额，原待审单失效。',
            ),
            FilledButton(
              onPressed: busy ? null : () => run('issue'),
              child: Text(view.replacing ? '替换原授权并确认' : '确认授权本周代买'),
            ),
          ],
          if (view.authorizationId.isNotEmpty) ...[
            if (mine)
              TextButton(
                onPressed: busy ? null : () => run('revoke'),
                child: const Text('撤销代买授权'),
              )
            else ...[
              TextField(
                key: const ValueKey('purchase-cents'),
                controller: amount,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(labelText: '代买金额（元）'),
              ),
              FilledButton(
                onPressed: busy ? null : () => run('record'),
                child: const Text('记录代买，越额送复核'),
              ),
            ],
            for (final line in view.entries.reversed) ...[
              Text(
                '${money(line.cents)} 元 · ${const {"pending": "待复核", "approved": "已批准", "rejected": "已拒绝", "recorded": "已记录"}[line.status]} · ${line.entryId.substring(0, 8)}',
              ),
              if (mine && line.status == 'pending')
                Wrap(
                  children: [
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => run('approve', entry: line.entryId),
                      child: const Text('批准本笔越额'),
                    ),
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => run('reject', entry: line.entryId),
                      child: const Text('拒绝本笔'),
                    ),
                  ],
                ),
            ],
          ],
        ],
      ],
    );
  }
}

import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import 'family_gift.dart' show ContributionPlayer;
import '../api/client.g.dart';
import 'identity/data/identity_repository.dart';

class LegacyReviewPage extends StatefulWidget {
  const LegacyReviewPage(
    this.repo,
    this.owner,
    this.family,
    this.subject, {
    super.key,
  });
  final IdentityRepository repo;
  final String owner, family;
  final OralPeer subject;
  @override
  State<LegacyReviewPage> createState() => _ReviewState();
}

class _ReviewState extends State<LegacyReviewPage> with WidgetsBindingObserver {
  final session = IdentityRepository.sessionRevision.value;
  DrillReceipt? receipt;
  CopyResult? copies;
  bool blocked = false;

  Future<void> claim([String item = '']) async {
    if (busy || session != IdentityRepository.sessionRevision.value) return;
    final id = ++epoch;
    final body = LegacyCopyRequest(
      family: widget.family,
      subject: widget.subject.ref,
      expected: widget.subject.name,
      revision: receipt!.revision,
      item: item,
    );
    setState(() {
      busy = true;
      copies = null;
    });
    CopyResult? result;
    try {
      result = await widget.repo
          .authenticatedOwner(widget.owner, (api, t) => api.legacyCopy(body, t))
          .timeout(const Duration(seconds: 5));
    } catch (_) {
      // A lost response is not proof that no receipt was recorded.
    }
    if (mounted && id == epoch) {
      setState(() {
        busy = false;
        copies = result;
        blocked = result == null;
      });
    }
  }

  bool busy = false, other = false;
  int epoch = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(clear);
    send('list');
  }

  void clear() {
    epoch++;
    if (mounted) {
      setState(() {
        receipt = null;
        copies = null;
        blocked = false;
        busy = false;
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) clear();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(clear);
    super.dispose();
  }

  Future<void> send(String action) async {
    if (busy || session != IdentityRepository.sessionRevision.value) return;
    final id = ++epoch;
    final body = Intake(
      family: widget.family,
      subject: widget.subject.ref,
      expected: widget.subject.name,
      nonce: const Uuid().v4(),
      revision: receipt?.revision ?? 0,
      category: other ? 'other' : '',
      action: action,
    );
    setState(() {
      busy = true;
      receipt = null;
      copies = null;
      blocked = false;
    });
    DrillReceipt? result;
    try {
      result = await widget.repo
          .authenticatedOwner(
            widget.owner,
            (api, t) => api.legacyReview(body, t),
          )
          .timeout(const Duration(seconds: 5));
    } catch (_) {
      // Never infer whether a timed-out write was accepted.
    }
    if (mounted && id == epoch) {
      setState(() {
        receipt = result;
        busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = receipt?.state;
    Widget action(String title, String op) =>
        FilledButton(onPressed: () => send(op), child: Text(title));
    return Scaffold(
      appBar: AppBar(title: const Text('人工核验申请与异议')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 14,
          children: [
            const Text('仅限虚构演练，不接受真实证明。正式核验与交付未开放。失联不触发交付，任何人都不能接管账号。'),
            if (session != IdentityRepository.sessionRevision.value)
              const Text('登录已变更，请返回')
            else if (busy)
              const Text('正在核对申请')
            else if (state == null) ...[
              const Text('暂时无法核对，请确认联网、演练环境与本人权限。'),
              action('重查申请', 'list'),
            ] else ...[
              Text('申请涉及 · ${widget.subject.name}'),
              Text(other ? '其他申请 · 单独受理' : '传承申请 · 仅核对本人接收资格'),
              const Text(
                '逐项核对申请人、证明、条件、最新意愿、素材授权与接收人。缺件或争议暂停相关事项。无安排不自动交付。回执只反映本人的申请进度。',
              ),
              Text(switch (state) {
                'new' => '尚未申请',
                'expired' => '演练申请已过期',
                'incomplete' || 'supplement' => '暂停 · 请补正模拟身份证明与条件凭据',
                'pending' => '已补正 · 待人工复核',
                'disputed' => '已提出异议 · 暂停相关事项',
                'appealed' => '已申诉 · 待独立复核',
                'reviewed' => '已复核 · 不代表获准领取',
                _ => '请重新核对',
              }),
              if (state == 'reviewed' && !other) ...[
                FilledButton(
                  onPressed: () => claim(),
                  child: const Text('核对最新安排'),
                ),
                if (blocked) const Text('暂不能确认领取结果，请刷新申请并重新核对。'),
                if (copies?.items.isEmpty == true) const Text('暂无可领取的副本'),
                for (final e in copies?.items ?? <CopyEntry>[])
                  if (e.missing)
                    Text('缺少可验证原件 · ${e.item.substring(0, 8)}')
                  else
                    FilledButton(
                      onPressed: () => claim(e.item),
                      child: Text(
                        '${e.received ? "查看已领取副本" : "领取指定副本"} · ${e.item.substring(0, 8)}',
                      ),
                    ),
                if (copies?.value.isNotEmpty == true) ...[
                  Text('领取回执 · ${copies!.receipt}'),
                  if (copies!.kind == '影像')
                    Image.memory(
                      base64Decode(copies!.value),
                      height: 140,
                      errorBuilder: (_, _, _) => const Text('影像无法显示'),
                    )
                  else if (['录音', '语音', '视频'].contains(copies!.kind))
                    ContributionPlayer(
                      copies!.value,
                      video: copies!.kind == '视频',
                    )
                  else
                    Text(copies!.value),
                ],
              ],
              if (state == 'new' || state == 'expired')
                action('提交虚构申请', 'apply'),
              if (state == 'incomplete' || state == 'supplement')
                action('补交模拟证明', 'correct'),
              if ([
                'pending',
                'reviewed',
                'incomplete',
                'appealed',
                'supplement',
              ].contains(state))
                action('提出接收人异议', 'object'),
              if (['disputed', 'reviewed', 'supplement'].contains(state))
                action('申诉并请求复核', 'appeal'),
              action('刷新申请进度', 'list'),
              TextButton(
                onPressed: () {
                  other = !other;
                  send('list');
                },
                child: Text(other ? '返回传承申请' : '其他申请单独受理'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

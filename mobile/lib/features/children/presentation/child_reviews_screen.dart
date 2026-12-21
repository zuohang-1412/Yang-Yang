import 'package:yangyang/app/design.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../../../api/transport.dart';
import '../data/child_review_repository.dart';
import 'review_screen_state.dart';

const _detail = TextStyle(color: Color(0xFF455D4B), height: 1.55);
const _heading = TextStyle(fontSize: 19, fontWeight: FontWeight.bold);
const _stages = {
  'submitted': '等待人工复核',
  'needs_info': '待补正',
  'supplemented': '已补正，等待复核',
  'returned': '复核未通过，可申诉',
  'appealed': '已申诉，等待复核',
  'revoked': '已结案，共同代管已撤回',
  'restored': '已结案，共同代管已恢复',
  'closed': '已结案，原变更未生效',
};
const _reasons = {
  'unreachable': '联系不上必要参与人',
  'qualification': '监护资格存疑',
  'withdrawal': '申请撤回共同代管',
  'declined': '复核拒绝结果',
};

String _tail(String id) =>
    (id.length > 6 ? id.substring(id.length - 6) : id).toUpperCase();
String _date(String time) {
  final t = DateTime.parse(time).toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${t.year}年${t.month}月${t.day}日 ${two(t.hour)}:${two(t.minute)}';
}

class ChildReviewsScreen extends ConsumerStatefulWidget {
  const ChildReviewsScreen({super.key});
  @override
  ConsumerState<ChildReviewsScreen> createState() => _ChildReviewsState();
}

class _ChildReviewsState
    extends ReviewScreenState<ChildReviewsScreen, ReviewOverview> {
  @override
  Future<ReviewOverview> readLatest() => ref.read(childReviewProvider).read();

  @override
  String get readError => '暂时无法核对授权，请联网刷新。';

  @override
  String get submitError => '未能核对提交结果，请刷新核对。不会自动重发。';

  Future<void> _confirm(
    String title,
    String detail,
    String button,
    Future<ReviewProgress> Function(ChildReviewRepository) submit,
  ) async {
    final snapshot = details;
    final agreed = await confirm(
      (context) => AlertDialog(
        scrollable: true,
        title: Text(title),
        content: Text(detail, style: _detail),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(button),
          ),
        ],
      ),
    );
    if (!mounted || !agreed || busy) return;
    if (details != snapshot) {
      setState(() => message = '页面已刷新，请重新核对后再提交。');
      return;
    }
    await refresh(
      submit: () async {
        try {
          await submit(ref.read(childReviewProvider));
          return null;
        } on ApiFailure catch (error) {
          if (error.code == 'review_unavailable' ||
              error.code == 'review_changed') {
            return '资格或进度已变化，请核对最新结果。';
          }
          rethrow;
        }
      },
    );
  }

  Widget _proposal(ReviewProposal item) {
    final who = '${item.childName} · ${item.managerName}';
    final ref = '申请尾号 ${_tail(item.invitationId)}';
    final status = switch (item.status) {
      'pending' => '等待确认',
      'declined' => '有人拒绝，变更未生效',
      'expired' => '已过期，变更未生效',
      'stale' => '需重新核验，变更未生效',
      'paused' => '变更已暂停，正在复核',
      _ => '请刷新核对',
    };
    final reasons = switch (item.status) {
      'pending' => ['unreachable', 'qualification'],
      'expired' => ['unreachable'],
      'stale' => ['qualification'],
      'declined' => ['declined'],
      _ => <String>[],
    };
    return _panel(who, [
      Text('拟共同维护基础资料 · $status', style: _detail),
      Text('$ref · ${_date(item.createdAt)}', style: _detail),
      for (final reason in reasons)
        OutlinedButton(
          onPressed: () => _confirm(
            '申请人工复核？',
            '$who\n$ref\n${_reasons[reason]}\n\n只暂停这次共同代管变更，其他授权与亲属关系保留。复核结束后，原申请也不会自动生效。',
            '确认申请复核',
            (repo) => repo.request(item, reason),
          ),
          child: Text(_reasons[reason]!),
        ),
    ]);
  }

  Widget _case(ReviewProgress item) {
    final who = '${item.childName} · ${item.managerName}';
    final withdrawal = item.reason == 'withdrawal';
    final ref = '复核尾号 ${_tail(item.caseId)}';
    final supplement = item.status == 'needs_info';
    return _panel(who, [
      Text('${_reasons[item.reason]} · $ref', style: _detail),
      const SizedBox(height: 6),
      Text(
        _stages[item.status] ?? '请刷新核对',
        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 17),
      ),
      if (withdrawal) Text('原授权尾号 ${item.sourceTail}', style: _detail),
      if (item.status == 'closed' || item.status == 'revoked')
        const Text('如需共同代管，请重新发起邀请，逐人确认。', style: _detail)
      else if (withdrawal && item.status != 'restored')
        const Text('复核期间仅暂停这项共同代管。亲属关系和其他授权保留。', style: _detail)
      else if (!withdrawal)
        const Text('仅暂停本次共同代管变更。其他已获准的记录仍可使用。', style: _detail),
      if (supplement || item.status == 'returned')
        FilledButton(
          onPressed: () => _confirm(
            supplement ? '补正申请资料？' : '申诉本次复核结果？',
            '$who\n$ref\n\n${supplement ? '请核对孩子和共同代管人。确认后仅模拟补交身份与资格说明，不上传真实材料。' : '请再次人工核对这份申请。申诉不会直接更改权限。'}',
            supplement ? '确认模拟补正' : '确认申诉',
            (repo) => repo.respond(item, supplement ? 'supplement' : 'appeal'),
          ),
          child: Text(supplement ? '补正资料' : '发起申诉'),
        ),
      Material(
        type: MaterialType.transparency,
        child: ExpansionTile(
          key: ValueKey('${item.caseId}-${item.version}'),
          tilePadding: EdgeInsets.zero,
          title: const Text('查看处理记录'),
          expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final event in item.history)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  '${_date(event.recordedAt)} · ${_stages[event.status]}',
                  style: _detail,
                ),
              ),
          ],
        ),
      ),
    ]);
  }

  Widget _panel(String title, List<Widget> content) => Container(
    padding: const EdgeInsets.all(16),
    margin: const EdgeInsets.only(top: 12),
    decoration: BoxDecoration(
      color: const Color(0xFFE6EEDC),
      borderRadius: BorderRadius.circular(20),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(title, style: _heading),
        const SizedBox(height: 7),
        ...content,
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final data = details;
    return Scaffold(
      appBar: AppBar(
        title: const Text('授权与复核'),
        actions: [
          IconButton(
            tooltip: '刷新授权与复核',
            onPressed: busy ? null : refresh,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 40),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 490),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Note(
                    Icons.policy_outlined,
                    '孩子本人和有效监护人可核对共同代管。复核过程仅作本机模拟，请勿提供真实资料。',
                    title: '核对共同代管',
                    tone: Leaf.lake,
                    tint: Leaf.sky,
                  ),
                  const SizedBox(height: 16),
                  if (busy) const LinearProgressIndicator(),
                  if (message != null) Text(message!, style: _detail),
                  if (data != null) ...[
                    if (data.reviews.cases.isNotEmpty) ...[
                      const Text('我的复核', style: _heading),
                      for (final item in data.reviews.cases) _case(item),
                      const SizedBox(height: 22),
                    ],
                    if (data.reviews.proposals.isNotEmpty) ...[
                      const Text('尚未生效的变更', style: _heading),
                      for (final item in data.reviews.proposals)
                        _proposal(item),
                      const SizedBox(height: 22),
                    ],
                    if (data.suspended.isNotEmpty) ...[
                      const Text('复核中暂停的共同代管', style: _heading),
                      for (final grant in data.suspended)
                        _panel('${grant.childName} · ${grant.managerName}', [
                          Text(
                            '共同维护基础资料已暂停 · 授权尾号 ${_tail(grant.authorizationRef)}',
                            style: _detail,
                          ),
                        ]),
                      const SizedBox(height: 22),
                    ],
                    const Text('已生效的共同代管', style: _heading),
                    if (data.grants.isEmpty && data.suspended.isEmpty)
                      const Text('暂无可查看的共同代管授权。', style: _detail),
                    if (data.grants.isEmpty && data.suspended.isNotEmpty)
                      const Text('暂无生效中的共同代管。', style: _detail),
                    for (final grant in data.grants)
                      _panel('${grant.childName} · ${grant.managerName}', [
                        Text(
                          '共同维护基础资料 · 授权尾号 ${_tail(grant.authorizationRef)}',
                          style: _detail,
                        ),
                        Text('${_date(grant.startsAt)} 起生效', style: _detail),
                        OutlinedButton(
                          onPressed: () => _confirm(
                            '申请撤回共同代管？',
                            '${grant.childName} · ${grant.managerName}\n授权尾号 ${_tail(grant.authorizationRef)}\n\n受理后立即暂停这项共同维护基础资料的权限。人工复核后决定撤回或恢复。亲属关系和其他授权保留。',
                            '确认申请撤回',
                            (repo) => repo.withdraw(grant),
                          ),
                          child: const Text('申请撤回'),
                        ),
                      ]),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

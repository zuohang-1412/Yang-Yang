import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../../../api/transport.dart';
import '../data/parent_repository.dart';

class GuardianReviewsScreen extends ConsumerStatefulWidget {
  const GuardianReviewsScreen({super.key});
  @override
  ConsumerState<GuardianReviewsScreen> createState() => _GuardianReviewsState();
}

class _GuardianReviewsState extends ConsumerState<GuardianReviewsScreen>
    with WidgetsBindingObserver {
  List<GuardianReview> _items = [];
  bool _busy = false;
  String? _message;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh({GuardianReview? subject, bool agree = false}) async {
    if (_busy) return;
    final repo = ref.read(parentRepositoryProvider);
    setState(() {
      _busy = true;
      _message = null;
      _items = [];
    });
    String? result;
    try {
      if (subject != null) {
        try {
          final choice = await repo.review(
            subject.invitationId,
            agree ? 'approve' : 'oppose',
          );
          result = switch (choice.status) {
            'accepted' => '所有必要确认已完成，共同代管已生效。',
            'declined' => '已记录不同意。本次申请已停止，原有代管不变。',
            _ => '已记录你的意见，仍需其他确认。',
          };
        } on ApiFailure catch (error) {
          if (error.code == 'guardians_changed') {
            result = '监护资格已变化，本次申请已停止，请发起人重新核对。';
          } else if (error.code == 'invitation_unavailable' ||
              error.code == 'invitation_expired') {
            result = '申请已变化或到期，请核对最新状态。';
          } else {
            rethrow;
          }
        }
      }
      if (!mounted) return;
      final items = await repo.reviews();
      if (mounted) {
        setState(() {
          _items = items;
          _message = result;
        });
      }
    } on ApiFailure catch (error) {
      if (!mounted) return;
      if (error.code == 'sign_in_required') {
        context.go('/');
        return;
      }
      _message = subject == null ? '暂时无法核对资格，请联网刷新。' : '请联网刷新并核对提交结果。不会自动代你重试。';
    } on PlatformException {
      _message = '请解锁设备后刷新。';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _choose(GuardianReview item, bool agree) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(agree ? '以监护人身份同意？' : '以监护人身份表示不同意？'),
        content: Text(
          '${_subject(item)}\n${_purpose(item)}\n\n${agree ? '仅代表你本人。受邀人接受，且所有有效监护人都明确同意后，才能共同代管。' : '本次申请将停止，原有代管和其他授权不变。'}',
          style: const TextStyle(height: 1.6),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(agree ? '确认同意' : '确认不同意'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true || _busy) return;
    if (!_items.contains(item)) {
      setState(() => _message = '名单已刷新，请重新核对后答复。');
      return;
    }
    await _refresh(subject: item, agree: agree);
  }

  String _subject(GuardianReview item) {
    final id = item.invitationId.toUpperCase();
    return '${item.childName} · 申请尾号 ${id.length > 6 ? id.substring(id.length - 6) : id}';
  }

  String _purpose(GuardianReview item) =>
      '${item.senderName}邀请${item.recipientName}共同维护孩子的基础资料。';

  Widget _card(GuardianReview item) {
    final total = item.reviewers.length;
    final agreed = item.reviewers.where((r) => r.approved).length;
    final end = DateTime.parse(item.expiresAt).toLocal();
    return Container(
      key: ValueKey(item.invitationId),
      padding: const EdgeInsets.all(18),
      margin: const EdgeInsets.only(bottom: 18),
      decoration: BoxDecoration(
        color: const Color(0xFFE6EEDC),
        borderRadius: BorderRadius.circular(22),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            _subject(item),
            style: const TextStyle(fontSize: 19, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 10),
          Text(
            _purpose(item),
            style: const TextStyle(fontSize: 17, height: 1.5),
          ),
          const SizedBox(height: 10),
          Text(item.recipientAgreed ? '受邀人已接受' : '等待受邀人单独接受'),
          const Divider(height: 28),
          if (item.needsRecheck)
            const Text('监护资格或必要参与人已变化。请发起人撤回旧申请，重新核对并邀请。原有代管不变。', style: _note)
          else if (total == 0)
            const Text('等待完成监护确认。受邀人可在家长与孩子中核对邀请。', style: _note)
          else ...[
            Text(
              '监护人已同意 $agreed / $total',
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            for (final r in item.reviewers)
              Text(
                '${r.nickname}${r.isMe ? '（我）' : ''} · ${r.approved ? '已同意' : '待确认'}',
                style: _note,
              ),
            if (item.canReview) ...[
              const SizedBox(height: 14),
              FilledButton(
                onPressed: () => _choose(item, true),
                child: const Text('我同意'),
              ),
              OutlinedButton(
                onPressed: () => _choose(item, false),
                child: const Text('我不同意'),
              ),
            ],
          ],
          const SizedBox(height: 12),
          Text(
            '有效至 ${end.year}年${end.month}月${end.day}日 ${TimeOfDay.fromDateTime(end).format(context)}',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('重大变更'),
      actions: [
        IconButton(
          tooltip: '刷新重大变更',
          onPressed: _busy ? null : () => _refresh(),
          icon: const Icon(Icons.refresh_rounded),
        ),
      ],
    ),
    body: SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 32),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  '共同代管申请',
                  style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 10),
                const Text('每位监护人只代表自己。未答复会继续等待，提交时再次核对资格。', style: _note),
                const SizedBox(height: 18),
                if (_busy) const LinearProgressIndicator(),
                if (_message case final text?)
                  Semantics(
                    liveRegion: true,
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 14),
                      child: Text(text, style: _note),
                    ),
                  ),
                if (!_busy && _items.isEmpty && _message == null)
                  const Text('暂无待确认的重大变更。', style: _note),
                for (final item in _items) _card(item),
                const SizedBox(height: 10),
                const Text(
                  '本地模拟核验，仅用于开发测试。',
                  textAlign: TextAlign.center,
                  style: _note,
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

const _note = TextStyle(fontSize: 15, height: 1.6, color: Color(0xFF425B49));

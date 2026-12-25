import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../../../api/transport.dart';
import '../data/parent_repository.dart';

class ParentActions extends ConsumerStatefulWidget {
  const ParentActions({
    required this.home,
    required this.child,
    required this.refresh,
    super.key,
  });
  final FamilyOverview home;
  final ChildSummary child;
  final Future<void> Function()? refresh;

  @override
  ConsumerState<ParentActions> createState() => _ParentActionsState();
}

class _ParentActionsState extends ConsumerState<ParentActions> {
  bool busy = false;
  String? error;
  Profile? get partner => widget.home.members
      .where((m) => m.relation == 'partner')
      .firstOrNull
      ?.profile;
  Profile? get other => partner ?? widget.child.parentContacts.firstOrNull;

  Future<void> inviteById() async {
    var value = '';
    final id = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('邀请另一位家长'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('邀请对方确认和${widget.child.nickname}的关系。'),
            const SizedBox(height: 16),
            TextField(
              autocorrect: false,
              enableSuggestions: false,
              textCapitalization: TextCapitalization.characters,
              decoration: const InputDecoration(
                labelText: '对方的秧秧 ID',
                hintText: 'YY 和 10 位数字',
              ),
              onChanged: (text) => value = text.trim().toUpperCase(),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, value),
            child: const Text('核对家长'),
          ),
        ],
      ),
    );
    if (!mounted || id == null) return;
    if (!RegExp(r'^YY[0-9]{10}$').hasMatch(id)) {
      setState(() => error = '请填写 YY 和 10 位数字。');
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    Profile? candidate;
    final home = widget.home;
    final child = widget.child;
    try {
      candidate = await ref
          .read(parentRepositoryProvider)
          .lookup(home, child, id);
    } on ApiFailure catch (e) {
      if (!mounted) return;
      if (e.code == 'sign_in_required') {
        context.go('/');
        return;
      }
      error = switch (e.code) {
        'network' => '暂时无法连接，请稍后重试。',
        'roster_changed' => '名单有变化，请刷新后核对。',
        _ => '无法邀请此账号，请核对对方的秧秧 ID 和家庭关系。',
      };
    } on PlatformException {
      error = '请解锁设备后重试。';
    } finally {
      if (mounted) setState(() => busy = false);
    }
    if (!mounted || candidate == null || widget.child != child) return;
    final person = candidate;
    await ask(
      '确认邀请这位家长？',
      '对方会看到你的昵称、ID、家名和孩子小名。确认后加入这个家，不会成为伴侣或代管人。',
      '发送亲子邀请',
      (repo) => repo.invite(home, child, person, joint: false),
      candidate: person,
    );
  }

  Future<void> run(
    Future<ParentResult> Function(ParentRepository) operation, {
    String? decision,
  }) async {
    final refresh = widget.refresh;
    if (busy || refresh == null) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final result = await operation(ref.read(parentRepositoryProvider));
      if (!mounted) return;
      await refresh();
      if (!mounted) return;
      final message = switch (result.status) {
        'accepted' => switch (decision) {
          'approve' || 'accept_joint' => '已开启共同代管',
          'mother' || 'father' => '亲子关系已确认',
          _ => '邀请已确认',
        },
        'declined' => '已拒绝邀请',
        'withdrawn' => '邀请已撤回',
        'pending' => switch (decision) {
          'accept_joint' => '已接受代管邀请',
          'approve' => '已同意代管',
          _ => '邀请已发送',
        },
        _ => '邀请已失效',
      };
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    } on ApiFailure catch (f) {
      if (!mounted) return;
      if (f.code == 'sign_in_required') {
        context.go('/');
        return;
      }
      if (f.code == 'invitation_unavailable') {
        final noParent = widget.child.otherParents.isEmpty;
        await refresh();
        if (!mounted) return;
        final confirmed = noParent && widget.child.otherParents.isNotEmpty;
        final text = switch (decision) {
          'withdraw' when confirmed => '对方已确认，无法撤回',
          'withdraw' => '这条邀请已无法撤回',
          'mother' || 'father' when confirmed => '亲子关系已确认',
          _ => '这条邀请已无法处理',
        };
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(text)));
        return;
      }
      error = switch (f.code) {
        'review_pending' => '代管申请正在复核',
        'guardians_required' => '共同代管需先核实监护人身份',
        'guardians_changed' => '监护人有变，本次申请已停止',
        'invitation_expired' => '邀请已过期，请重新发起。',
        'network' => '未收到结果，请刷新后查看',
        'roster_changed' => '家庭成员已变动，请重新确认',
        _ => '暂时无法处理这条邀请',
      };
      if (f.code != 'network' && f.code != 'guardians_required') {
        await refresh();
      }
    } on PlatformException {
      error = '请解锁设备后重试。';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> ask(
    String title,
    String body,
    String action,
    Future<ParentResult> Function(ParentRepository) operation, {
    Profile? candidate,
    String? decision,
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(title),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            details(candidate),
            const SizedBox(height: 14),
            Text(body, style: const TextStyle(height: 1.6)),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
        ],
      ),
    );
    if (mounted && confirmed == true) await run(operation, decision: decision);
  }

  Widget details([Profile? candidate]) {
    final person = candidate ?? other;
    return Text(
      '${widget.home.name} · ${widget.child.nickname}\n${person?.nickname ?? '账号不可用'}  ${person?.yangyangId ?? ''}',
      style: const TextStyle(height: 1.6, fontWeight: FontWeight.w600),
    );
  }

  void invite(bool joint) => ask(
    joint ? '邀请共同代管？' : '邀请另一位家长？',
    joint
        ? '对方接受、所有监护人同意后，可一起编辑孩子的基本资料，不能代登录或换绑账号。'
        : '请对方确认和孩子的关系。不会开通代管或共享私人记录。',
    joint ? '发送代管邀请' : '发送亲子邀请',
    (repo) => repo.invite(widget.home, widget.child, other!, joint: joint),
  );

  Future<void> chooseRole(ParentNotice notice) async {
    String? role;
    final response = await showDialog<String>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          scrollable: true,
          title: const Text('你和孩子的关系'),
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              details(),
              const SizedBox(height: 14),
              const Text('确认后不会自动获得代管权。', style: TextStyle(height: 1.6)),
              const SizedBox(height: 10),
              Wrap(
                spacing: 12,
                children: [
                  for (final value in ['mother', 'father'])
                    ChoiceChip(
                      label: Text(value == 'mother' ? '妈妈' : '爸爸'),
                      selected: role == value,
                      onSelected: (_) => update(() => role = value),
                    ),
                ],
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: role == null
                  ? null
                  : () => Navigator.pop(context, role),
              child: const Text('仅确认亲子关系'),
            ),
          ],
        ),
      ),
    );
    if (mounted && response != null) {
      await run((repo) => repo.decide(notice, response), decision: response);
    }
  }

  Widget button(String label, VoidCallback action, {bool subtle = false}) {
    final callback = busy || widget.refresh == null ? null : action;
    return subtle
        ? TextButton(onPressed: callback, child: Text(label))
        : OutlinedButton(onPressed: callback, child: Text(label));
  }

  List<Widget> pending(ParentNotice notice) {
    final joint = notice.kind == 'joint_basic';
    final sent = notice.direction == 'sent';
    final kind = joint ? '代管' : '亲子';
    final name = other?.nickname ?? '对方';
    final target = sent ? name : '你';
    final end = DateTime.parse(notice.expiresAt).toLocal();
    return [
      const SizedBox(height: 8),
      Text(
        notice.recipientAgreed
            ? '${sent ? name : '你'}已接受，等待监护人确认'
            : sent
            ? '等待$name确认$kind邀请'
            : '$name发来了$kind邀请',
        style: const TextStyle(fontWeight: FontWeight.w600),
      ),
      Text(
        '有效至 ${end.year} 年 ${end.month} 月 ${end.day} 日 ${TimeOfDay.fromDateTime(end).format(context)}',
        style: Theme.of(context).textTheme.bodySmall,
      ),
      if (sent)
        button(
          '撤回$kind邀请',
          () => ask(
            '撤回这份邀请？',
            '撤回后，对方不能再接受。',
            '确认撤回',
            (repo) => repo.decide(notice, 'withdraw'),
            decision: 'withdraw',
          ),
          subtle: true,
        )
      else if (!notice.recipientAgreed) ...[
        if (!joint)
          button('确认亲子关系', () => chooseRole(notice))
        else
          button(
            '接受代管邀请',
            () => ask(
              '接受代管邀请？',
              '所有监护人同意后，你可以编辑孩子的基本资料，不能代登录或换绑账号。',
              '同意参与代管',
              (repo) => repo.decide(notice, 'accept_joint'),
              decision: 'accept_joint',
            ),
          ),
        button(
          '拒绝$kind邀请',
          () => ask(
            '拒绝这份邀请？',
            '拒绝不会改变现有关系。',
            '确认拒绝',
            (repo) => repo.decide(notice, 'decline'),
            decision: 'decline',
          ),
          subtle: true,
        ),
      ],
      if (joint && notice.canReview) ...[
        const Divider(),
        Text('监护人确认 · 是否同意$target一起管理孩子的资料？'),
        Wrap(
          spacing: 8,
          children: [
            button(
              '同意代管',
              () => ask(
                '以监护人身份同意？',
                '$target接受邀请、所有监护人同意后生效。',
                '确认同意',
                (repo) => repo.decide(notice, 'approve'),
                decision: 'approve',
              ),
            ),
            button(
              '不同意',
              () => ask(
                '不同意本次代管？',
                '申请将结束，现有关系和代管权限不变。',
                '确认不同意',
                (repo) => repo.decide(notice, 'oppose'),
                decision: 'oppose',
              ),
              subtle: true,
            ),
          ],
        ),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) {
    final child = widget.child;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (child.canInviteParent)
          button('邀请另一位家长', partner == null ? inviteById : () => invite(false)),
        if (child.canInviteJoint && other != null)
          if (child.jointNeedsVerification)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text('共同代管需先核实监护人身份', textAlign: TextAlign.center),
            )
          else
            button('邀请共同代管', () => invite(true)),
        for (final notice in child.parentInvitations) ...pending(notice),
        if (busy) const LinearProgressIndicator(),
        if (error case final message?)
          Semantics(
            liveRegion: true,
            child: Text(
              message,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
      ],
    );
  }
}

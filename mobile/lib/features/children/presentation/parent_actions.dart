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
            Text('只邀请对方确认与${widget.child.nickname}的关系。先核对昵称和 ID，再决定是否发送。'),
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
      '对方会看到你的昵称、ID、家庭名称和孩子小名。确认后加入原家庭，不建立伴侣关系，也不会自动获得代管权。',
      '发送亲子邀请',
      (repo) => repo.invite(home, child, person, joint: false),
      candidate: person,
    );
  }

  Future<void> run(
    Future<ParentResult> Function(ParentRepository) operation,
  ) async {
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
        'accepted' => '已确认，可在小家或孩子的档案查看。',
        'declined' => '已拒绝，原有关系和权限保持不变。',
        'withdrawn' => '邀请已撤回。',
        'pending' => '已记录，等待其他确认。',
        _ => '邀请已失效，请核对最新状态。',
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
      error = switch (f.code) {
        'review_pending' => '这项共同代管正在复核，暂时不能重复邀请。',
        'guardians_required' => '尚未核实全部监护资格。请先核验，再发送共同代管邀请。',
        'guardians_changed' => '监护资格有变化，本次申请已停止。请重新核验并邀请。',
        'invitation_expired' => '邀请已过期，请重新发起。',
        'network' => '暂未收到结果，请先刷新小家核对。',
        'roster_changed' => '成员名单有变化，请重新核对。',
        _ => '邀请或权限已变化，请核对当前状态。',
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
    if (mounted && confirmed == true) await run(operation);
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
        ? '范围仅限维护孩子的基础资料。对方须单独接受，全部有效监护人确认后生效。不能替孩子登录或换绑账号。'
        : '请对方本人确认与孩子的关系。确认后沿用已有成员身份。不会开通代管或共享私人记录。',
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
          title: const Text('你是孩子的谁？'),
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              details(),
              const SizedBox(height: 14),
              const Text(
                '只确认亲子称呼。你仍是原来的家庭成员，不会自动获得代管权。',
                style: TextStyle(height: 1.6),
              ),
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
      await run((repo) => repo.decide(notice, response));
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
            ? '${sent ? '对方' : '你'}已接受，等待监护确认。'
            : sent
            ? '等待$name确认$kind邀请'
            : '$name发来了$kind邀请',
        style: const TextStyle(fontWeight: FontWeight.w600),
      ),
      if (joint)
        const Text(
          '范围仅限孩子的基础资料。本人接受和监护人确认分开办理。',
          style: TextStyle(height: 1.55),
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
            '撤回后对方无法再确认。原有关系和权限不变。',
            '确认撤回',
            (repo) => repo.decide(notice, 'withdraw'),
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
              '愿意共同维护基础资料吗？',
              '仅维护孩子的基础资料。全部有效监护人确认后才会生效，不会获得孩子的登录或换绑权限。',
              '同意参与代管',
              (repo) => repo.decide(notice, 'accept_joint'),
            ),
          ),
        button(
          '拒绝$kind邀请',
          () => ask(
            '拒绝这份邀请？',
            '原有关系和权限不变。',
            '确认拒绝',
            (repo) => repo.decide(notice, 'decline'),
          ),
          subtle: true,
        ),
      ],
      if (joint && notice.canReview) ...[
        const Divider(),
        Text('请以监护人身份确认，是否允许$target共同维护孩子的基础资料？'),
        Wrap(
          spacing: 8,
          children: [
            button(
              '同意代管',
              () => ask(
                '以监护人身份同意？',
                '同意$target共同维护孩子的基础资料。所有必要确认齐全后生效。',
                '确认同意',
                (repo) => repo.decide(notice, 'approve'),
              ),
            ),
            button(
              '不同意',
              () => ask(
                '不同意本次代管？',
                '本次申请将停止，已确认的亲子关系和已有代管不变。',
                '确认不同意',
                (repo) => repo.decide(notice, 'oppose'),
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
        for (final parent in child.otherParents)
          Text('${parent.nickname}是${parent.role == 'mother' ? '妈妈' : '爸爸'}'),
        if (child.canInviteParent)
          button('邀请另一位家长', partner == null ? inviteById : () => invite(false)),
        if (child.canInviteJoint && other != null)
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

import 'package:yangyang/app/design.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../../../api/client.g.dart';
import '../../../api/transport.dart';
import '../data/invitation_repository.dart';
import 'elder_invitation_card.dart';

typedef ElderTarget = ({FamilyOverview home, ChildSummary child});

class ElderInvitationScreen extends ConsumerStatefulWidget {
  ElderInvitationScreen({required ElderTarget target, super.key})
    : home = target.home,
      child = target.child,
      roster = null,
      person = null;
  const ElderInvitationScreen.delegated({
    required Roster this.roster,
    required RosterPerson this.person,
    super.key,
  }) : home = null,
       child = null;
  final FamilyOverview? home;
  final ChildSummary? child;
  final Roster? roster;
  final RosterPerson? person;

  @override
  ConsumerState<ElderInvitationScreen> createState() =>
      _ElderInvitationScreenState();
}

class _ElderInvitationScreenState extends ConsumerState<ElderInvitationScreen> {
  final _id = TextEditingController();
  String? _role, _error;
  bool _busy = false;
  Profile? _candidate;
  ElderRequest? _request;
  bool _uncertain = false;

  @override
  void dispose() {
    _id.dispose();
    super.dispose();
  }

  void _change(String? role) => setState(() {
    _role = role;
    _candidate = null;
    _request = null;
    _error = null;
  });

  Future<void> _submit() async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    final id = _id.text.trim().toUpperCase();
    final role = _role;
    if (role == null || !RegExp(r'^YY[0-9]{10}$').hasMatch(id)) {
      setState(() => _error = '请选好称呼，填写 YY 开头、后接 10 位数字的完整 ID。');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final repo = ref.read(invitationProvider);

    final proposed = ElderCandidate(
      familyId: widget.home?.familyId ?? widget.roster!.familyId,
      rosterVersion: widget.home?.rosterVersion ?? widget.roster!.rosterVersion,
      childRef: widget.child?.childRef ?? widget.person!.ref,
      role: role,
      yangyangId: id,
    );
    final request = _request;
    try {
      if (request == null) {
        final person = await repo.lookupElder(proposed);
        if (!mounted || person.yangyangId != id) return;
        _candidate = person;
        _request = ElderRequest(
          familyId: proposed.familyId,
          rosterVersion: proposed.rosterVersion,
          childRef: proposed.childRef,
          role: role,
          yangyangId: id,
          requestId: const Uuid().v4(),
        );
      } else {
        if (request.yangyangId != id || request.role != role) {
          _change(role);
          return;
        }
        _uncertain = true;
        await repo.inviteElder(request);
        if (mounted) Navigator.of(context).pop(true);
      }
    } on ApiFailure catch (failure) {
      if (!mounted) return;
      if (failure.code == 'sign_in_required') {
        context.go('/');
        return;
      }
      if (failure.code != 'network') {
        _uncertain = false;
        _change(role);
      }
      _error = switch (failure.code) {
        'self_invitation' => '不能邀请自己，请核对长辈的秧秧 ID。',
        'family_unavailable' || 'roster_changed' => '家庭成员或权限已变化，请返回小家刷新。',
        'elder_ineligible' => '请核对账号和已有关系。长辈须已成年并结束代管。',
        'already_invited' => '这位长辈已有待确认的邀请，请先查看邀请结果。',
        'network' => _uncertain ? '发送结果尚未确认，可重试同一请求，或返回小家刷新。' : '暂时无法连接，请稍后重试。',
        _ => '暂时无法邀请这位长辈，请核对完整 ID。',
      };
    } on PlatformException {
      _error = '请解锁设备后重试。';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(invitationProvider);

    final editable = !_busy && !_uncertain;
    final home = widget.home;
    final name = home?.name ?? widget.roster!.name;
    final children =
        home?.children.map((c) => c.childRef).toList() ??
        widget.roster!.people.where((p) => p.child).map((p) => p.ref).toList();
    final nickname = widget.child?.nickname ?? widget.person!.name;
    final number =
        1 + children.indexOf(widget.child?.childRef ?? widget.person!.ref);
    final subject = children.length > 1 ? '档案 $number · $nickname' : nickname;
    final linked =
        widget.child?.linkedElders.map((e) => e.profile.yangyangId).toSet() ??
        <String>{};
    final relatives = [
      for (final member in home?.members ?? const <FamilyMember>[])
        if (member.relation == 'elder' &&
            !linked.contains(member.profile.yangyangId))
          member.profile,
    ];
    return Scaffold(
      appBar: AppBar(
        title: const Text('邀请长辈'),
        systemOverlayStyle: SystemUiOverlayStyle.dark,
        backgroundColor: Colors.transparent,
        scrolledUnderElevation: 0,
      ),
      body: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(22, 14, 22, 38),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 450),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Note(
                    Icons.family_restroom_rounded,
                    '请选择长辈和孩子的关系。',
                    title: children.length > 1 ? '$name · 档案 $number' : name,
                    tone: Leaf.ochre,
                    tint: Leaf.cream,
                  ),
                  if (relatives.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    const Text(
                      '选择家中已有的长辈',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      '只为这个孩子确认关系，不增加成员。确认后默认开启这个孩子的日常照护。',
                      style: TextStyle(height: 1.5),
                    ),
                    for (final person in relatives)
                      OutlinedButton.icon(
                        onPressed: editable
                            ? () {
                                FocusScope.of(context).unfocus();
                                _id.text = person.yangyangId;
                                _change(null);
                              }
                            : null,
                        icon: const Icon(Icons.person_outline),
                        label: Column(
                          children: [
                            Text('选择${person.nickname}'),
                            Text(
                              person.yangyangId,
                              style: const TextStyle(fontSize: 13),
                            ),
                          ],
                        ),
                      ),
                    const Divider(height: 24),
                  ],
                  const SizedBox(height: 10),
                  Text(
                    '邀请$nickname的哪位长辈？',
                    style: const TextStyle(
                      fontSize: 23,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 10,
                    runSpacing: 6,
                    children: [
                      for (final entry in elderRoles.entries)
                        ChoiceChip(
                          label: Text(entry.value),
                          selected: _role == entry.key,
                          onSelected: editable
                              ? (_) => _change(entry.key)
                              : null,
                        ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  TextField(
                    controller: _id,
                    enabled: editable,
                    autocorrect: false,
                    enableSuggestions: false,
                    textCapitalization: TextCapitalization.characters,
                    onChanged: (_) => _change(_role),
                    decoration: const InputDecoration(
                      labelText: '长辈的秧秧 ID',
                      hintText: 'YY + 10 位数字',
                    ),
                  ),
                  const SizedBox(height: 16),
                  if (_candidate case final person?) ...[
                    Container(
                      padding: const EdgeInsets.all(18),
                      decoration: BoxDecoration(
                        color: const Color(0xFFE6EEDC),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${person.nickname} · ${person.yangyangId}',
                            style: const TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            relatives.any(
                                  (p) => p.yangyangId == person.yangyangId,
                                )
                                ? '请对方确认是「$subject」的${elderRoles[_role]}。不增加成员，确认后默认开启这个孩子的日常照护，不影响其他孩子。'
                                : '邀请对方以$subject的${elderRoles[_role]}身份加入「$name」。',
                            style: const TextStyle(height: 1.6),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                  ],
                  const Text(
                    '每位长辈用原账号单独确认，其他家庭的称呼不变。加入不授予代管或监护资格。加入后可看家庭名、邀请人和与孩子的称呼。默认可查看和记录这个孩子的睡眠、饮食和排便。家长可随时关闭。账本和相册需另行授权。',
                    style: TextStyle(
                      fontSize: 16,
                      height: 1.6,
                      color: Color(0xFF526754),
                    ),
                  ),
                  if (_error case final message?)
                    Semantics(
                      liveRegion: true,
                      child: Padding(
                        padding: const EdgeInsets.only(top: 14),
                        child: Text(
                          message,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      ),
                    ),
                  const SizedBox(height: 20),
                  if (_busy) const LinearProgressIndicator(),
                  FilledButton(
                    onPressed: _busy ? null : _submit,
                    child: Text(
                      _uncertain
                          ? '重试同一请求'
                          : _candidate == null
                          ? '核对长辈身份'
                          : '发送长辈邀请',
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

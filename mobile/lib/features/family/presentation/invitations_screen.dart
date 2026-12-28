import "../../museum.dart";
import "../../oral_history.dart";
import "../../parent_assistance.dart";
import 'home_view_panel.dart';
import "../../medicine.dart";

import 'package:yangyang/app/design.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../../../api/transport.dart';

import '../data/invitation_repository.dart';
import 'elder_family_card.dart';
import 'elder_invitation_card.dart';
import '../../identity/data/identity_repository.dart';
import '../data/solo_households.dart';
import 'invite_form.dart';
import 'invitation_widgets.dart';
import 'content_screen.dart';
import 'family_card.dart';
import 'invitation_history.dart';
import 'roster_screen.dart';

class InvitationsScreen extends ConsumerStatefulWidget {
  const InvitationsScreen({super.key, this.embedded = false});
  final bool embedded;

  @override
  ConsumerState<InvitationsScreen> createState() => _InvitationsScreenState();
}

class _InvitationsScreenState extends ConsumerState<InvitationsScreen> {
  String? _homeId;
  List<LocalFamily> _spaces = [];
  int _selection = 0;
  List<LocalFamily> _otherHomes = [];

  List<FamilyOverview> get _active =>
      _homes.where((h) => !_solo.contains(h.familyId)).toList();

  void _select(String? id) {
    _homeId = id;
    _selection++;
  }

  bool _waiting(FamilyOverview home) => home.children.any(
    (c) => c.parentInvitations.any(
      (n) => (n.direction == 'received' && !n.recipientAgreed) || n.canReview,
    ),
  );
  List<PartnerInvitation> _items = [];
  List<PartnerInvitation> _history = [];
  List<FamilyOverview> _homes = [];
  List<ElderInvitation> _elders = [];
  List<ElderFamily> _joined = [];
  final _revision = IdentityRepository.sessionRevision.value;
  String? _owner;
  Set<String> _solo = {};
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void dispose() {
    _scroll.dispose();

    super.dispose();
  }

  Future<void> _run(Future<void> Function(InvitationRepository) work) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final repo = ref.read(invitationProvider);
      try {
        await work(repo);
      } on ApiFailure catch (failure) {
        if (!mounted) return;
        if (failure.code == 'invitation_unavailable' ||
            failure.code == 'invitation_expired') {
          await _load(repo);
          if (!mounted) return;
          _error = failure.code == 'invitation_expired'
              ? '邀请已过期，可以重新发起。'
              : '邀请已有新结果，已为你刷新。';
          _scrollToTop();
          return;
        }
        rethrow;
      }
    } on ApiFailure catch (failure) {
      if (!mounted) return;
      if (failure.code == 'sign_in_required') {
        context.go('/');
        return;
      }
      _error = switch (failure.code) {
        'roster_changed' => '成员名单有变化，请刷新后重新核对。',
        'already_partners' => '你们已是伴侣，请刷新查看小家。',
        'already_invited' => '你已发送过邀请，请等待对方确认。',
        'partner_unavailable' => '请核对完整 ID。双方须成年并结束代管才能建家。',
        'network' => '暂时无法连接。可稍后重试或刷新列表核对结果。',
        _ => '操作未完成，请刷新后重试。',
      };
    } on PlatformException {
      _error = '请解锁设备后重试。';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _refresh() => _run((repo) async {
    await _load(repo);
  });

  Future<void> _load(InvitationRepository repo) async {
    final identity = ref.read(identityProvider);
    final owner = await identity.diaryOwner();
    if (owner == null ||
        _revision != IdentityRepository.sessionRevision.value) {
      throw const ApiFailure('sign_in_required');
    }
    final result = await repo.list();
    final spaces = await identity.authenticated(
      (api, token) => api.localFamilies(token),
    );
    final solo = await soloHouseholds(identity, owner, result.families);
    if (!mounted || _revision != IdentityRepository.sessionRevision.value) {
      return;
    }
    _owner = owner;
    _solo = solo;
    _items = result.invites;
    _history = result.history;
    _homes = result.families;
    _spaces = spaces.items;
    _otherHomes = spaces.items
        .where((s) => !_homes.any((home) => home.familyId == s.familyId))
        .toList();
    _elders = result.elders;
    _joined = result.elderFamilies;
    final active = _active;
    if (!active.any((h) => h.familyId == _homeId) &&
        !_otherHomes.any((h) => h.familyId == _homeId)) {
      _select(
        (active.where(_waiting).firstOrNull ?? active.firstOrNull)?.familyId ??
            _otherHomes.firstOrNull?.familyId,
      );
    }
  }

  void _scrollToTop() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  final _scroll = ScrollController();

  int? _pendingChildNumber(ElderInvitation item) {
    if (item.direction == 'sent' && item.status == 'pending') {
      for (final home in _homes) {
        if (home.children.length < 2) continue;
        for (final (index, child) in home.children.indexed) {
          if (child.pendingElderInvitations.any(
            (e) => e.invitationId == item.invitationId,
          )) {
            return index + 1;
          }
        }
      }
    }
    return null;
  }

  Widget _elder(ElderInvitation item, {BuildContext? sheet}) =>
      ElderInvitationCard(
        childNumber: _pendingChildNumber(item),
        key: ValueKey(item.invitationId),
        item: item,
        onDecision: _busy
            ? null
            : (action) {
                if (sheet != null) Navigator.pop(sheet);
                _run((repo) async {
                  await repo.decideElder(item, action);
                  await _load(repo);
                  if (mounted) _scrollToTop();
                });
              },
      );

  Future<void> _review(PartnerInvitation item) async {
    final accept = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => InviteReview(item)),
    );
    if (!mounted ||
        accept == null ||
        _revision != IdentityRepository.sessionRevision.value) {
      return;
    }
    await _run((repo) async {
      if (accept && item.direction == 'received') {
        final home = await repo.accept(item.invitationId);
        if (!mounted) return;
        _homes = [home, ..._homes.where((h) => h.familyId != home.familyId)];
        _select(home.familyId);
        _toast('已建立「${home.name}」');
      } else if (!accept) {
        final sent = item.direction == 'sent';
        final result = sent
            ? await repo.withdraw(item.invitationId)
            : await repo.decline(item.invitationId);
        if (!mounted) return;
        _history = [
          result,
          ..._history.where((i) => i.invitationId != result.invitationId),
        ];
        _toast(sent ? '邀请已撤回' : '邀请已拒绝');
      }
      _items.removeWhere((i) => i.invitationId == item.invitationId);
      _scrollToTop();
    });
  }

  void _toast(String text) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));

  Future<void> _form({bool receive = false}) async {
    final result = await Navigator.push<Object>(
      context,
      MaterialPageRoute(
        builder: (_) => InviteForm(receive: receive, owner: _owner!),
      ),
    );
    if (!mounted) return;
    if (result is PartnerInvitation && result.status == 'pending') {
      setState(() {
        _items = [
          result,
          ..._items.where((i) => i.invitationId != result.invitationId),
        ];
      });
      _toast(result.direction == 'sent' ? '邀请已发送，等待对方确认。' : '对方已邀请你，请查看收到的邀请。');
      _scrollToTop();
    } else if (result != null || receive) {
      await _refresh();
    }
  }

  Future<void> _open(String route) async {
    await context.push<Object?>(route);
    if (mounted) await _refresh();
  }

  Future<void> _page(Widget page) async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(builder: (_) => page),
    );
    if (mounted) await _refresh();
  }

  Future<void> _inbox() async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (c) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 28),
          children: [
            const Text('家庭邀请', style: Leaf.title),
            const SizedBox(height: 14),
            Surface(
              padding: 0,
              child: Column(
                children: [
                  FamilyLink(
                    Icons.favorite_border_rounded,
                    '邀请伴侣',
                    () => Navigator.pop(c, 'invite'),
                    note: '双方确认后建立新的小家',
                    tone: Leaf.clay,
                    tint: Leaf.blush,
                  ),
                  FamilyLink(
                    Icons.qr_code_scanner_rounded,
                    '扫码或输入邀请码',
                    () => Navigator.pop(c, 'scan'),
                    tone: Leaf.lake,
                    tint: Leaf.sky,
                  ),
                  FamilyLink(
                    Icons.family_restroom_rounded,
                    '亲子邀请',
                    () => Navigator.pop(c, 'parent'),
                    note: '查看其他家庭发来的邀请',
                  ),
                ],
              ),
            ),
            if (_history.isEmpty) const Section('邀请记录'),
            if (_history.isEmpty && _elders.every((e) => e.status == 'pending'))
              const Text('暂无已结束的邀请', style: Leaf.caption),
            if (_history.isNotEmpty) InvitationHistory(items: _history),
            for (final e in _elders.where((e) => e.status != 'pending'))
              _elder(e, sheet: c),
          ],
        ),
      ),
    );
    if (!mounted || _revision != IdentityRepository.sessionRevision.value) {
      return;
    }
    if (choice == 'invite') await _form();
    if (choice == 'scan') await _form(receive: true);
    if (choice == 'parent') await _open('/parents');
  }

  Future<void> _switchFamily() async {
    final next = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (c) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 28),
          children: [
            const Text('切换家庭', style: Leaf.title),
            const SizedBox(height: 12),
            for (final space in _otherHomes)
              ListTile(
                title: Text(space.name),
                subtitle: Text('编号 ${space.familyId.substring(0, 6)}'),
                trailing: space.familyId == _homeId
                    ? const Icon(Icons.check_rounded)
                    : null,
                onTap: () => Navigator.pop(c, space.familyId),
              ),
            for (final home in _active)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Mark(Icons.home_outlined),
                title: Text(home.name),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '编号 ${home.familyId.substring(0, home.familyId.length.clamp(0, 6))}',
                    ),
                    if (_waiting(home))
                      const Text('有邀请待查看', style: TextStyle(color: Leaf.clay)),
                  ],
                ),
                trailing: home.familyId == _homeId
                    ? const Icon(Icons.check_rounded, color: Leaf.green)
                    : null,
                onTap: () => Navigator.pop(c, home.familyId),
              ),
          ],
        ),
      ),
    );
    if (!mounted ||
        next == null ||
        _revision != IdentityRepository.sessionRevision.value) {
      return;
    }
    if (_active.any((h) => h.familyId == next) ||
        _otherHomes.any((h) => h.familyId == next)) {
      setState(() => _select(next));
      _scrollToTop();
    }
  }

  Widget _services({required bool general}) {
    final archive = FamilyLink(
      Icons.menu_book_outlined,
      '孩子的档案',
      () => _open('/children'),
      note: '成长记录、监护与代管',
      tone: Leaf.ochre,
      tint: Leaf.cream,
    );
    final access = [
      FamilyLink(
        Icons.shield_outlined,
        '照护权限',
        () => _open(
          _homeId == null
              ? '/care'
              : '/care?family=${Uri.encodeQueryComponent(_homeId!)}',
        ),
        note: '安排照护和查看邀请',
        tone: Leaf.lake,
        tint: Leaf.sky,
      ),
      if (!general || _solo.isNotEmpty)
        FamilyLink(
          Icons.share_outlined,
          '共享与权限',
          () => _page(const ContentScreen()),
          note: '选择和家人共享的内容',
        ),
    ];
    return Surface(
      padding: 0,
      child: Column(
        children: [
          ExpansionTile(
            key: ValueKey(general),
            leading: Icon(
              general ? Icons.more_horiz_rounded : Icons.verified_user_outlined,
              color: Leaf.lake,
            ),
            title: Text(
              general ? '更多服务' : '照护与共享',
              style: Leaf.title.copyWith(fontSize: 16),
            ),
            tilePadding: const EdgeInsets.symmetric(
              horizontal: 18,
              vertical: 4,
            ),
            childrenPadding: const EdgeInsets.only(bottom: 6),
            children: [
              if (_active.isEmpty) archive,
              ...access,
              if (general || _joined.isNotEmpty)
                FamilyLink(
                  Icons.groups_outlined,
                  '成员与退出家庭',
                  () => _page(const RosterScreen()),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _card(FamilyOverview home) => FamilyCard(
    key: ValueKey(home.familyId),
    home: home,
    onManage: (child) => _page(
      RosterScreen(
        familyId: home.familyId,
        overview: home,
        selectedRef: child?.childRef,
      ),
    ),
  );

  Iterable<PartnerInvitation> get _pending => [
    ..._items.where((i) => i.direction == 'received'),
    ..._items.where((i) => i.direction == 'sent'),
  ];

  @override
  Widget build(BuildContext context) {
    ref.watch(invitationProvider);
    final active = _active;
    final count = active.length + _otherHomes.length;
    final space = _otherHomes.where((h) => h.familyId == _homeId).firstOrNull;
    final current = space != null
        ? null
        : active.where((h) => h.familyId == _homeId).firstOrNull ??
              active.firstOrNull;
    final otherWaiting = active
        .where((h) => h.familyId != _homeId && _waiting(h))
        .length;
    final first = _pending.firstOrNull;
    final ready = _owner != null;
    final general = active.isEmpty && _joined.isEmpty;

    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: !widget.embedded,
        title: Text('家人', style: Leaf.title.copyWith(fontSize: 29)),
        centerTitle: false,
        titleSpacing: 20,
        toolbarHeight: 68,
        systemOverlayStyle: SystemUiOverlayStyle.dark,
        actions: [
          IconButton(
            onPressed: _busy ? null : _refresh,
            tooltip: '刷新邀请',
            icon: const Icon(Icons.refresh_rounded, size: 21),
          ),
          Tooltip(
            message: '邀请记录',
            child: TextButton.icon(
              style: TextButton.styleFrom(
                backgroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(horizontal: 13),
              ),
              onPressed: _busy || !ready ? null : _inbox,
              icon: const Icon(Icons.mail_outline_rounded, size: 19),
              label: const Text('邀请'),
            ),
          ),
          const SizedBox(width: 14),
        ],
      ),
      body: SafeArea(
        top: false,
        child: RefreshIndicator(
          onRefresh: _refresh,
          child: SingleChildScrollView(
            controller: _scroll,
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 32),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_busy) const LinearProgressIndicator(),
                    if (_error case final message?)
                      Note(
                        Icons.info_outline,
                        message,
                        tint: Leaf.blush,
                        tone: Leaf.clay,
                      ),
                    if (ready)
                      IgnorePointer(
                        ignoring: _busy,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (general)
                              InviteHero(
                                first,
                                first == null
                                    ? () => _form()
                                    : () => _review(first),
                              ),
                            for (final item in _pending.skip(general ? 1 : 0))
                              PendingInvite(item, () => _review(item)),
                            for (final e in _elders.where(
                              (e) =>
                                  e.direction == 'received' &&
                                  e.status == 'pending',
                            ))
                              _elder(e),
                            if (count > 1)
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      otherWaiting > 0
                                          ? '另有 $otherWaiting 个家庭有邀请'
                                          : '我的家庭 · $count',
                                      style: Leaf.caption,
                                    ),
                                  ),
                                  TextButton.icon(
                                    onPressed: _switchFamily,
                                    icon: const Icon(
                                      Icons.swap_horiz_rounded,
                                      size: 20,
                                    ),
                                    label: const Text('切换家庭'),
                                  ),
                                ],
                              ),
                            if (!_busy && _error == null)
                              if (_spaces
                                      .where((s) => s.familyId == _homeId)
                                      .firstOrNull
                                  case final LocalFamily selected)
                                HomeViewPanel(
                                  selected,
                                  _owner!,
                                  ref.read(identityProvider),
                                  key: ValueKey(_selection),
                                ),
                            if (space != null)
                              ListTile(
                                title: Text(space.name),
                                subtitle: Text(
                                  '普通成员 · ${space.names}\n仅显示你有权查看的成员。',
                                ),
                              ),
                            if (space != null)
                              AssistanceButton(family: space.familyId),
                            if (space != null) MuseumButton(space.familyId),
                            if (space != null) OralButton(space.familyId),
                            if (current != null) _card(current),
                            if (current != null &&
                                current.members.any((m) => m.relation == "me"))
                              TextButton(
                                onPressed: () => Navigator.of(context).push(
                                  MaterialPageRoute(
                                    builder: (_) => MedicineScreen(current),
                                  ),
                                ),
                                child: const Text("家庭药箱"),
                              ),
                            for (final item in _joined.where(
                              (h) => h.familyId.isEmpty
                                  ? _homeId == null
                                  : h.familyId == _homeId,
                            ))
                              ElderFamilyCard(home: item),
                            for (final e in _elders.where(
                              (e) =>
                                  e.direction == 'sent' &&
                                  e.status == 'pending',
                            ))
                              _elder(e),
                            if (general) ...[
                              Surface(
                                padding: 0,
                                child: Column(
                                  children: [
                                    if (first != null)
                                      FamilyLink(
                                        Icons.favorite_border_rounded,
                                        '邀请伴侣',
                                        () => _form(),
                                        tone: Leaf.clay,
                                        tint: Leaf.blush,
                                      ),
                                    FamilyLink(
                                      Icons.qr_code_scanner_rounded,
                                      '扫码或输入邀请码',
                                      () => _form(receive: true),
                                      tone: Leaf.lake,
                                      tint: Leaf.sky,
                                    ),
                                    const Divider(
                                      height: 1,
                                      indent: 16,
                                      endIndent: 16,
                                    ),
                                    FamilyLink(
                                      Icons.spa_outlined,
                                      '为孩子建家',
                                      () => _open('/start-family'),
                                      note: '先添加孩子，稍后邀请家人',
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 14),
                            ],
                            _services(general: general),
                            if (_solo.isNotEmpty) ...[
                              const SizedBox(height: 14),
                              Surface(
                                padding: 0,
                                child: ExpansionTile(
                                  leading: const Icon(
                                    Icons.history_rounded,
                                    color: Leaf.soft,
                                  ),
                                  title: const Text('家庭记录'),
                                  subtitle: const Text(
                                    '只有你的家庭',
                                    style: Leaf.caption,
                                  ),
                                  childrenPadding: const EdgeInsets.fromLTRB(
                                    16,
                                    0,
                                    16,
                                    14,
                                  ),
                                  children: [
                                    for (final h in _homes.where(
                                      (h) => _solo.contains(h.familyId),
                                    ))
                                      FamilyLink(
                                        Icons.home_outlined,
                                        h.name,
                                        () => _page(
                                          RosterScreen(familyId: h.familyId),
                                        ),
                                        note:
                                            '编号 ${h.familyId.substring(0, h.familyId.length.clamp(0, 6))}',
                                      ),
                                  ],
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

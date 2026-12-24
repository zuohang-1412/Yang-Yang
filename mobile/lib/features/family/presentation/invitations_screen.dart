import '../../birth_story.dart';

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
  final _selectedKey = GlobalKey();
  String? _selectedRef;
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
        'partner_unavailable' => '暂时无法邀请这个账号，请核对完整 ID。',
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
    final solo = await soloHouseholds(identity, owner, result.families);
    if (!mounted || _revision != IdentityRepository.sessionRevision.value) {
      return;
    }
    _owner = owner;
    _solo = solo;
    _items = result.invites;
    _history = result.history;
    _homes = result.families;
    _elders = result.elders;
    _joined = result.elderFamilies;
  }

  void _scrollToTop() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  final _scroll = ScrollController();

  Future<void> _addChild(FamilyOverview home) async {
    final result = await context.push<Object>('/register-child', extra: home);
    if (!mounted || result == null) return;
    setState(() => _selectedRef = null);
    await _refresh();
    if (!mounted) return;
    if (result is! String || _error != null) {
      _scrollToTop();
      return;
    }
    // 按服务端的成员引用重新定位，禁止通过同名或列表位置猜测。
    final found = _homes.any(
      (item) =>
          item.familyId == home.familyId &&
          item.children.any((c) => c.childRef == result),
    );
    if (!found) {
      setState(() => _error = '这份档案已不在当前名单中，请重新核对。');
      return;
    }
    setState(() => _selectedRef = result);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = _selectedKey.currentContext;
      if (mounted && target != null) {
        Scrollable.ensureVisible(target, alignment: .25);
      }
    });
  }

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
        _selectedRef = null;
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

  Future<void> _elderInvite(FamilyOverview home, ChildSummary child) async {
    final sent = await context.push<bool>(
      '/invite-elder',
      extra: (home: home, child: child),
    );
    if (!mounted || sent != true) return;
    await _refresh();
    if (!mounted) return;
    _scrollToTop();
    _toast('已提交长辈邀请，请查看确认状态。');
  }

  Future<void> _inbox() => showModalBottomSheet<void>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    builder: (c) => ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 30),
      children: [
        const Text('邀请记录', style: Leaf.title),
        if (_history.isEmpty && _elders.every((e) => e.status == 'pending'))
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 20),
            child: Text('暂无已结束的邀请', style: Leaf.caption),
          ),
        if (_history.isNotEmpty) InvitationHistory(items: _history),
        for (final e in _elders.where((e) => e.status != 'pending'))
          _elder(e, sheet: c),
      ],
    ),
  );

  Widget _card(FamilyOverview home) => FamilyCard(
    key: ValueKey(home.familyId),
    home: home,
    selectedKey: _selectedKey,
    selectedRef: _selectedRef,
    refresh: _refresh,
    onInviteElder: (child) => _elderInvite(home, child),
    onAddChild: () => _addChild(home),
    onManage: () => _page(RosterScreen(familyId: home.familyId)),
  );

  Iterable<PartnerInvitation> get _pending => [
    ..._items.where((i) => i.direction == 'received'),
    ..._items.where((i) => i.direction == 'sent'),
  ];

  @override
  Widget build(BuildContext context) {
    ref.watch(invitationProvider);
    final active = _homes.where((h) => !_solo.contains(h.familyId));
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
            tooltip: '成员与退出家庭',
            onPressed: _busy ? null : () => _page(const RosterScreen()),
            icon: const Icon(Icons.groups_outlined),
          ),
          IconButton(
            onPressed: _busy ? null : _refresh,
            tooltip: '刷新邀请',
            icon: const Icon(Icons.refresh_rounded, size: 21),
          ),
          IconButton.filledTonal(
            style: IconButton.styleFrom(
              backgroundColor: Colors.white,
              foregroundColor: Leaf.ink,
            ),
            onPressed: _busy || !ready ? null : _inbox,
            tooltip: '邀请记录',
            icon: const Icon(Icons.history_rounded, size: 22),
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
                            for (final home in active) _card(home),
                            for (final item in _joined)
                              ElderFamilyCard(home: item),
                            for (final e in _elders.where(
                              (e) =>
                                  e.direction == 'sent' &&
                                  e.status == 'pending',
                            ))
                              _elder(e),
                            Surface(
                              padding: 0,
                              child: Column(
                                children: [
                                  if (!general || first != null)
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
                                  if (general)
                                    FamilyLink(
                                      Icons.spa_outlined,
                                      '为孩子建家',
                                      () => _open('/start-family'),
                                      note: '一个人也能为孩子建家',
                                    ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 14),
                            Surface(
                              padding: 0,
                              child: Column(
                                children: [
                                  FamilyLink(
                                    Icons.family_restroom_rounded,
                                    '家长与孩子',
                                    () => _open('/parents'),
                                  ),
                                  FamilyLink(
                                    Icons.menu_book_outlined,
                                    '孩子的档案',
                                    () => _open('/children'),
                                  ),
                                  if (_owner != null)
                                    FamilyLink(
                                      Icons.auto_stories_outlined,
                                      '给宝宝留出生故事',
                                      () {
                                        final owner = _owner!;
                                        final repo = ref.read(identityProvider);
                                        Navigator.of(context).push(
                                          MaterialPageRoute<void>(
                                            builder: (_) =>
                                                BirthStory(repo, owner),
                                          ),
                                        );
                                      },
                                    ),
                                  FamilyLink(
                                    Icons.shield_outlined,
                                    '照护权限',
                                    () => _open('/care'),
                                    tone: Leaf.lake,
                                    tint: Leaf.sky,
                                  ),
                                  if (active.isNotEmpty ||
                                      _joined.isNotEmpty ||
                                      _solo.isNotEmpty)
                                    FamilyLink(
                                      Icons.shield_outlined,
                                      '共享与权限',
                                      () => _page(const ContentScreen()),
                                    ),
                                  if (_joined.isNotEmpty)
                                    FamilyLink(
                                      Icons.groups_outlined,
                                      '家庭管理员与成员名单',
                                      () => _page(const RosterScreen()),
                                    ),
                                ],
                              ),
                            ),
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
                                    '仅剩你一人的家庭',
                                    style: Leaf.caption,
                                  ),
                                  childrenPadding: const EdgeInsets.fromLTRB(
                                    16,
                                    0,
                                    16,
                                    14,
                                  ),
                                  children: [
                                    const Text(
                                      '这些家庭目前只有你。保留原有记录，不会与新家合并。',
                                      style: Leaf.caption,
                                    ),
                                    for (final h in _homes.where(
                                      (h) => _solo.contains(h.familyId),
                                    ))
                                      FamilyLink(
                                        Icons.home_outlined,
                                        h.name,
                                        () => _page(
                                          RosterScreen(familyId: h.familyId),
                                        ),
                                        note: '仅自己 · 查看家庭管理',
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

import '../../diary.dart';

import 'package:yangyang/app/design.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../../../api/client.g.dart';
import '../../../api/transport.dart';
import '../../assistant.dart';
import '../data/invitation_repository.dart';
import 'elder_family_card.dart';
import 'elder_invitation_card.dart';
import 'face_card.dart';
import 'family_card.dart';
import 'invitation_history.dart';
import 'roster_screen.dart';

class InvitationsScreen extends ConsumerStatefulWidget {
  const InvitationsScreen({super.key});

  @override
  ConsumerState<InvitationsScreen> createState() => _InvitationsScreenState();
}

class _InvitationsScreenState extends ConsumerState<InvitationsScreen> {
  final _id = TextEditingController();
  final _selectedKey = GlobalKey();
  String? _selectedRef;
  List<PartnerInvitation> _items = [];
  List<PartnerInvitation> _history = [];
  List<FamilyOverview> _homes = [];
  List<ElderInvitation> _elders = [];
  List<ElderFamily> _joined = [];
  bool _showForm = false;
  Profile? _candidate;
  late String _requestId;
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
    _id.dispose();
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
        'self_invitation' => '不能邀请自己，请核对对方的秧秧 ID。',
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
    final result = await repo.list();
    _items = result.invites;
    _history = result.history;
    _homes = result.families;
    _elders = result.elders;
    _joined = result.elderFamilies;
  }

  Future<void> _close(PartnerInvitation item) async {
    final sent = item.direction == 'sent';
    final action = sent ? '撤回' : '拒绝';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text('$action这份邀请？'),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _PartnerCard(partner: item.partner),
            const SizedBox(height: 16),
            const Text('这份邀请将失效，双方不会建家。以后可以重新发起邀请。', style: _note),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text('确认$action'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    await _run((repo) async {
      final result = sent
          ? await repo.withdraw(item.invitationId)
          : await repo.decline(item.invitationId);
      if (!mounted) return;
      _items.removeWhere((i) => i.invitationId == item.invitationId);
      _history = [
        result,
        ..._history.where((i) => i.invitationId != result.invitationId),
      ];
    });
  }

  Future<void> _review(PartnerInvitation item) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('一起建立小家？'),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _PartnerCard(partner: item.partner),
            const SizedBox(height: 16),
            const Text(
              '接受后，你们将成为伴侣，共同管理新家的名称和成员名单。已有家庭不会合并，私人记录不会自动共享。',
              style: _note,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('暂不处理'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('接受并建家'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _run((repo) async {
      final home = await repo.accept(item.invitationId);
      if (!mounted) return;
      _items.removeWhere((i) => i.invitationId == item.invitationId);
      _homes = [home, ..._homes.where((h) => h.familyId != home.familyId)];
      _showForm = false;
      _id.clear();
      _scrollToTop();
    });
  }

  void _scrollToTop() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  final _scroll = ScrollController();

  Future<void> _reloadAfterSend(InvitationRepository repo) async {
    _candidate = null;
    _id.clear();
    await _load(repo);
    if (mounted) _scrollToTop();
  }

  void _openForm() => setState(() {
    _showForm = true;
  });

  void _lookup() {
    FocusScope.of(context).unfocus();
    final id = _id.text.trim().toUpperCase();
    if (!RegExp(r'^YY[0-9]{10}$').hasMatch(id)) {
      setState(() => _error = '请填写 YY 开头、后接 10 位数字的完整 ID。');
      return;
    }
    _run((repo) async {
      final profile = await repo.lookup(id);
      if (!mounted || _id.text.trim().toUpperCase() != id) return;
      _candidate = profile;
      _requestId = const Uuid().v4();
    });
  }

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

  void _send(Profile candidate) {
    _run((repo) async {
      final result = await repo.send(candidate.yangyangId, _requestId);
      if (!mounted) return;
      if (result.status != 'pending') {
        await _reloadAfterSend(repo);
        return;
      }
      _items = [
        result,
        ..._items.where((i) => i.invitationId != result.invitationId),
      ];
      _candidate = null;
      _id.clear();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            result.direction == 'sent' ? '邀请已发送，等待对方确认。' : '对方已邀请你，请查看收到的邀请。',
          ),
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(invitationProvider);
    final candidate = _candidate;
    return Scaffold(
      appBar: AppBar(
        title: const Text('小家与邀请'),
        backgroundColor: Colors.transparent,
        scrolledUnderElevation: 0,
        systemOverlayStyle: SystemUiOverlayStyle.dark,
        actions: [
          IconButton(
            onPressed: _busy ? null : _refresh,
            tooltip: '刷新邀请',
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: SingleChildScrollView(
          controller: _scroll,
          padding: const EdgeInsets.fromLTRB(22, 22, 22, 40),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 450),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (candidate == null) ...[
                    for (final item in _elders.where(
                      (i) => i.direction == 'received',
                    ))
                      _elder(item),
                    OutlinedButton(
                      onPressed: _busy
                          ? null
                          : () async {
                              await Navigator.of(context).push(
                                MaterialPageRoute<void>(
                                  builder: (_) => const Diary(pickFamily: true),
                                ),
                              );
                              if (mounted) await _refresh();
                            },
                      child: const Text('切换家庭'),
                    ),
                    if (_homes.isNotEmpty || _joined.isNotEmpty)
                      OutlinedButton(
                        onPressed: _busy
                            ? null
                            : () async {
                                await Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                    builder: (_) => const RosterScreen(),
                                  ),
                                );
                                if (mounted) await _refresh();
                              },
                        child: const Text('家庭管理员与成员名单'),
                      ),
                    if (_homes.isNotEmpty || _joined.isNotEmpty)
                      const SizedBox(height: 14),
                    for (final home in _joined) ElderFamilyCard(home: home),
                    for (final home in _homes)
                      FamilyCard(
                        key: ValueKey(home.familyId),
                        selectedKey: _selectedKey,
                        selectedRef: _selectedRef,
                        home: home,
                        refresh: _busy ? null : _refresh,
                        onInviteElder: _busy
                            ? null
                            : (child) async {
                                final sent = await context.push<bool>(
                                  '/invite-elder',
                                  extra: (home: home, child: child),
                                );
                                if (mounted && sent == true) {
                                  await _refresh();
                                  if (!context.mounted) return;
                                  _scrollToTop();
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                      content: Text('已提交长辈邀请，请查看确认状态。'),
                                    ),
                                  );
                                }
                              },
                        onAddChild: _busy ? null : () => _addChild(home),
                      ),
                    for (final item in _elders.where(
                      (i) => i.direction == 'sent',
                    ))
                      _elder(item),
                    if ((_homes.isNotEmpty ||
                            _elders.isNotEmpty ||
                            _joined.isNotEmpty) &&
                        !_showForm)
                      OutlinedButton(
                        onPressed: _busy ? null : _openForm,
                        child: const Text('邀请伴侣'),
                      )
                    else ...[
                      const Landscape(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Mark(
                              Icons.favorite_border_rounded,
                              tint: Leaf.blush,
                              tone: Leaf.clay,
                            ),
                            SizedBox(height: 16),
                            FractionallySizedBox(
                              widthFactor: .68,
                              child: Text('邀请伴侣一起建家', style: Leaf.title),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 18),
                      Surface(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const SizedBox(height: 10),
                            const Text(
                              '输入对方的完整秧秧 ID。核对昵称后再发送邀请，双方确认前不会建家。',
                              style: _note,
                            ),
                            const SizedBox(height: 20),
                            TextField(
                              controller: _id,
                              enabled: !_busy,
                              textCapitalization: TextCapitalization.characters,
                              autocorrect: false,
                              enableSuggestions: false,
                              onSubmitted: (_) => _lookup(),
                              decoration: const InputDecoration(
                                labelText: '对方的秧秧 ID',
                                hintText: 'YY + 10 位数字',
                              ),
                            ),
                            const SizedBox(height: 16),
                            FilledButton(
                              onPressed: _busy ? null : _lookup,
                              child: const Text('核对身份'),
                            ),
                          ],
                        ),
                      ),
                      const Section('其他邀请方式'),
                      FaceCard(refresh: _refresh),
                    ],
                  ] else ...[
                    const Text('确认邀请这位伴侣？', style: _title),
                    const SizedBox(height: 16),
                    _PartnerCard(partner: candidate),
                    const SizedBox(height: 16),
                    const Text(
                      '邀请对方成为伴侣并新建一个小家。对方同意后才会建家，私人记录不会自动共享。',
                      style: _note,
                    ),
                    const SizedBox(height: 20),
                    FilledButton(
                      onPressed: _busy ? null : () => _send(candidate),
                      child: const Text('确认发送'),
                    ),
                    TextButton(
                      onPressed: _busy
                          ? null
                          : () => setState(() {
                              _candidate = null;
                              _error = null;
                            }),
                      child: const Text('取消'),
                    ),
                  ],
                  if (_busy)
                    const Padding(
                      padding: EdgeInsets.only(top: 16),
                      child: LinearProgressIndicator(),
                    ),
                  if (_error case final message?)
                    Semantics(
                      liveRegion: true,
                      child: Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: Text(
                          message,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      ),
                    ),
                  if (candidate == null && !_busy) ...[
                    const SizedBox(height: 12),
                    if (_items.isEmpty &&
                        _homes.isEmpty &&
                        _history.isEmpty &&
                        _elders.isEmpty &&
                        _joined.isEmpty &&
                        _error == null)
                      const Padding(
                        padding: EdgeInsets.only(top: 6),
                        child: Text(
                          '目前没有伴侣邀请',
                          style: _note,
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ..._section('received', '收到的邀请'),
                    ..._section('sent', '发出的邀请'),
                    if (_history.isNotEmpty) InvitationHistory(items: _history),
                    const SizedBox(height: 18),
                    const AssistantButton(fromFamily: true),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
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

  Widget _elder(ElderInvitation item) => ElderInvitationCard(
    childNumber: _pendingChildNumber(item),
    key: ValueKey(item.invitationId),
    item: item,
    onDecision: _busy
        ? null
        : (action) => _run((repo) async {
            await repo.decideElder(item, action);
            await _load(repo);
            if (mounted) _scrollToTop();
          }),
  );

  Iterable<Widget> _section(String direction, String title) sync* {
    final group = _items.where((i) => i.direction == direction);
    if (group.isEmpty) return;
    yield const SizedBox(height: 32);
    yield Text(
      title,
      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
    );
    for (final item in group) {
      yield const SizedBox(height: 12);
      yield _PartnerCard(
        partner: item.partner,
        expiresAt: item.expiresAt,
        status: direction == 'sent' ? '等待对方确认' : '等待你确认',
      );
      final received = item.direction == 'received';
      yield const SizedBox(height: 10);
      yield Wrap(
        alignment: WrapAlignment.end,
        spacing: 12,
        runSpacing: 8,
        children: [
          OutlinedButton(
            onPressed: _busy ? null : () => _close(item),
            child: Text(received ? '拒绝邀请' : '撤回邀请'),
          ),
          if (received)
            FilledButton(
              onPressed: _busy ? null : () => _review(item),
              child: const Text('查看邀请'),
            ),
        ],
      );
    }
  }
}

const _title = TextStyle(fontSize: 24, fontWeight: FontWeight.w700);
const _note = TextStyle(fontSize: 15, height: 1.6, color: Color(0xFF526754));

class _PartnerCard extends StatelessWidget {
  const _PartnerCard({required this.partner, this.status, this.expiresAt});
  final String? expiresAt;

  String _deadline(String iso) {
    final date = DateTime.parse(iso).toLocal();
    String two(int value) => value.toString().padLeft(2, '0');
    return '有效至 ${date.year} 年 ${date.month} 月 ${date.day} 日 ${two(date.hour)}:${two(date.minute)}';
  }

  final Profile partner;
  final String? status;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: const Color(0xFFE6EEDC),
      borderRadius: BorderRadius.circular(20),
    ),
    child: Padding(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              CircleAvatar(
                backgroundColor: const Color(0xFFFFFBF1),
                child: Image.asset(
                  'assets/sprout.png',
                  width: 28,
                  excludeFromSemantics: true,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      partner.nickname,
                      style: const TextStyle(
                        fontSize: 19,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(partner.yangyangId, style: _note),
                  ],
                ),
              ),
            ],
          ),
          if (status != null) ...[
            const Divider(height: 26),
            const Text('成为伴侣 · 新建小家', style: _note),
            if (expiresAt case final end?) Text(_deadline(end), style: _note),
            Text(
              status!,
              style: const TextStyle(fontWeight: FontWeight.w700, height: 1.7),
            ),
          ],
        ],
      ),
    ),
  );
}

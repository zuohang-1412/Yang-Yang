import '../../object_cards.dart';
import '../../family_activities.dart';
import '../../sleep.dart';
import '../../feeding.dart';

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../../identity/data/identity_repository.dart';

import 'package:yangyang/app/design.dart';

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../../../api/client.g.dart';
import '../../../api/transport.dart';
import '../data/care_repository.dart';
import 'care_form.dart';
import 'checklist.dart';
import 'temporary.dart';
import 'delegated_purchase.dart';
import 'exchange_share.dart';

class CareScreen extends ConsumerStatefulWidget {
  const CareScreen({super.key, this.family});
  final String? family;
  @override
  ConsumerState<CareScreen> createState() => _CareScreenState();
}

class _CareScreenState extends ConsumerState<CareScreen>
    with WidgetsBindingObserver {
  List<CareOption> _options = [];
  List<CareInvitation> _grants = [];
  CareView? _view;
  String? _visible, _message;
  bool _busy = false;
  int _revision = 0;
  final _scroll = ScrollController();
  Timer? _timer;
  Timer? _watch;
  final scope = IdentityRepository.receiptScope.value;
  final session = IdentityRepository.sessionRevision.value;
  static const vault = FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.unlocked_this_device,
    ),
  );
  String? slot;
  bool legacy = false;
  ({
    String grantId,
    String category,
    String requestId,
    String label,
    int occurredMs,
  })?
  _draft;
  bool get current =>
      mounted &&
      scope == IdentityRepository.receiptScope.value &&
      session == IdentityRepository.sessionRevision.value;
  Future<void> restoreDraft() async {
    if (slot != null) return;
    final base = await ref
        .read(identityProvider)
        .authenticated(
          (_, token) async =>
              'care.pending.${sha256.convert(utf8.encode(token))}',
        );
    // 旧版五字段草稿只在账号入口核对，不能从显示名称推断家庭。
    final key = widget.family == null ? base : '$base.home.${widget.family}';
    legacy = widget.family != null && await vault.containsKey(key: base);
    final data = await vault.read(key: key);
    if (!current) return;
    if (data != null) {
      final d = jsonDecode(data);
      _draft = (
        grantId: d[0] as String,
        category: d[1] as String,
        requestId: d[2] as String,
        label: d[3] as String,
        occurredMs: d[4] as int,
      );
    }
    slot = key;
  }

  List<CareInvitation> cached = [];
  Future<void> remember(List<CareInvitation> grants) async {
    if (!current || slot == null) return;
    cached = [];
    final subset = grants.where(
      (g) =>
          g.role != 'temporary' &&
          g.direction == 'received' &&
          g.access == 'record' &&
          _live(g),
    );
    await vault.write(
      key: '$slot.grants',
      value: jsonEncode([for (final g in subset) g.toJson()]),
    );
  }

  Future<void> readOffline() async {
    if (!current || slot == null) return;
    final data = await vault.read(key: '$slot.grants');
    if (!current || data == null) return;
    final list = (jsonDecode(data) as List)
        .map((v) => CareInvitation.fromJson(v))
        .where(_live)
        .toList();
    if (list.isEmpty) return;
    setState(() => cached = list);
    _timer?.cancel();
    final end = list
        .map((g) => DateTime.parse(g.endsAt))
        .reduce((a, b) => a.isBefore(b) ? a : b);
    _timer = Timer(end.difference(DateTime.now()), () {
      if (current) setState(() => cached = []);
    });
  }

  Future<void> discard() async {
    if (slot == null) return;
    await vault.delete(key: slot!);
    if (current) setState(() => _draft = null);
  }

  bool _ready(CareInvitation g) => g.historyMs == 0 || g.takenAt.isNotEmpty;

  bool _live(CareInvitation g) {
    final now = DateTime.now();
    return _ready(g) &&
        g.status == 'accepted' &&
        !now.isBefore(DateTime.parse(g.startsAt)) &&
        now.isBefore(DateTime.parse(g.endsAt));
  }

  // 本轮联调只在照护页面前台且仍有有效邀请时检查变更。
  void _watchAccess() {
    _watch?.cancel();
    if (!_grants.any((g) => g.status == 'accepted' || g.status == 'pending')) {
      return;
    }
    _watch = Timer(const Duration(seconds: 5), () async {
      if (!mounted || _busy) return;
      final revision = _revision;
      try {
        final result = await ref.read(careProvider).grants(widget.family);
        if (!mounted || revision != _revision) return;
        await remember(result.items);
        if (!current || revision != _revision) return;
        setState(() {
          _grants = result.items;
          if (!_grants.any((g) => g.grantId == _visible && _live(g))) {
            _view = null;
            _visible = null;
          }
        });
        _schedule();
      } on ApiFailure catch (error) {
        if (!mounted || revision != _revision) return;
        if (error.code == 'sign_in_required') {
          context.go('/');
          return;
        }
        _hideAccess();
        if (error.code == "network") await readOffline();
      } on PlatformException {
        if (mounted && revision == _revision) _hideAccess();
      }
    });
  }

  void _hideAccess() {
    _timer?.cancel();
    setState(() {
      _view = null;
      _visible = null;
      _grants = [];
      _options = [];
      _message = '暂时无法核对照护权限。已隐藏示例，请联网后刷新。';
    });
  }

  Future<void> _revoke(CareInvitation grant) async {
    final agreement = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(grant.status == 'pending' ? '撤回这份邀请？' : '停止这份照护？'),
        scrollable: true,
        content: Text(
          '${grant.familyName} · ${grant.recipientName}\n${_summary(grant)}\n\n停止后，对方不能再使用这份授权。亲属关系和原记录署名不变，已另存的副本无法收回。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(grant.status == 'pending' ? '确认撤回' : '确认撤销'),
          ),
        ],
      ),
    );
    if (mounted && agreement == true) {
      await _load(action: (repo) => repo.revoke(grant));
    }
  }

  Future<void> _record(CareInvitation grant, {bool offline = false}) async {
    if (!_live(grant)) return;
    if (_busy || _draft != null) return;
    final id = const Uuid().v4();
    if (!current || slot == null) return;
    _draft = (
      grantId: grant.grantId,
      category: grant.category,
      requestId: id,
      occurredMs: DateTime.now().millisecondsSinceEpoch,
      label:
          '${grant.familyName} · ${grant.childName} · ${categoryTitle(grant.category)}',
    );
    if (offline) {
      setState(() => _busy = true);
      try {
        await persist();
      } on PlatformException {
        _draft = null;
        _message = '未能保存，请解锁设备重试';
      } finally {
        if (current) setState(() => _busy = false);
      }
      return;
    }
    await _resubmit(grant);
  }

  Future<void> persist() async {
    final draft = _draft!;
    await vault.write(
      key: slot!,
      value: jsonEncode([
        draft.grantId,
        draft.category,
        draft.requestId,
        draft.label,
        draft.occurredMs,
      ]),
    );
  }

  Future<void> _resubmit([CareInvitation? inspect]) async {
    final draft = _draft;
    if (_busy || draft == null) return;
    await _load(
      action: (repo) async {
        final revision = _revision;
        await persist();
        if (!current || revision != _revision) {
          throw const ApiFailure('network');
        }
        final fresh = await repo.grants(widget.family);
        await remember(fresh.items);
        if (!current || revision != _revision) {
          throw const ApiFailure('network');
        }
        for (final g in fresh.items) {
          if (g.grantId != draft.grantId ||
              g.category != draft.category ||
              g.direction != 'received' ||
              g.access != 'record' ||
              draft.occurredMs <
                  DateTime.parse(g.startsAt).millisecondsSinceEpoch ||
              draft.occurredMs >=
                  DateTime.parse(g.endsAt).millisecondsSinceEpoch ||
              !_live(g)) {
            continue;
          }
          final result = await repo.record(
            g,
            draft.requestId,
            draft.occurredMs,
          );
          if (_draft == draft) await discard();
          return result;
        }
        await discard();
        throw const ApiFailure('draft_unavailable');
      },
      inspect: inspect,
    );
  }

  @override
  void initState() {
    super.initState();
    IdentityRepository.receiptScope.addListener(_invalidate);
    IdentityRepository.sessionRevision.addListener(_invalidate);
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  void _invalidate() {
    _revision++;
    _watch?.cancel();
    _timer?.cancel();
    setState(() {
      cached = [];
      _grants = [];
      _options = [];
      _draft = null;
      _view = null;
      _visible = null;
    });
  }

  @override
  void dispose() {
    IdentityRepository.receiptScope.removeListener(_invalidate);
    IdentityRepository.sessionRevision.removeListener(_invalidate);
    WidgetsBinding.instance.removeObserver(this);
    _watch?.cancel();
    _timer?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _load();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _revision++;
      _watch?.cancel();
      setState(() {
        _view = null;
        _visible = null;
        _options = [];
        _grants = [];
        _busy = false;
      });
      _timer?.cancel();
    }
  }

  void _schedule() {
    _watchAccess();
    _timer?.cancel();
    final now = DateTime.now();
    final times = [
      for (final g in _grants.where(
        (g) => g.status == 'pending' || g.status == 'accepted',
      )) ...[DateTime.parse(g.startsAt), DateTime.parse(g.endsAt)],
    ].where((t) => t.isAfter(now)).toList()..sort();
    if (times.isNotEmpty) {
      _timer = Timer(
        times.first.difference(now) + const Duration(milliseconds: 100),
        () {
          if (mounted) _load();
        },
      );
    }
  }

  Future<void> _sleepFor(CareOption child) async {
    final repo = ref.read(identityProvider);
    final revision = _revision;
    try {
      final children = await repo.authenticated(
        (api, t) => api.managedChildren(t),
      );
      if (!current || revision != _revision || !mounted) return;
      final c = children.items
          .where(
            (c) =>
                c.familyId == child.familyId &&
                c.childRef == child.childRef &&
                c.rosterVersion == child.rosterVersion,
          )
          .firstOrNull;
      if (c == null) throw const ApiFailure('roster_changed');
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => SleepPage(
            repo,
            '${c.familyId}/${c.childRef}/${c.authorizationRef}',
            '${c.familyName} · ${c.childName}',
          ),
        ),
      );
    } on ApiFailure {
      if (current && revision == _revision) {
        setState(() => _message = '请联网刷新，重新核对代管权限。');
      }
    }
  }

  Future<void> _load({
    Future<Object> Function(CareRepository)? action,
    CareInvitation? inspect,
  }) async {
    if (_busy || !current) return;
    final revision = ++_revision;
    _watch?.cancel();
    final repo = ref.read(careProvider);
    setState(() {
      _busy = true;
      _message = null;
      _view = null;
      _visible = null;
    });
    try {
      await restoreDraft();
      if (!current || revision != _revision) return;
      if (action != null) await action(repo);
      final grants = await repo.grants(widget.family);
      await remember(grants.items);
      final options = await repo.options();
      final view = inspect == null ? null : await repo.view(inspect);
      if (!mounted || revision != _revision) return;
      _options = options.items
          .where((c) => widget.family == null || c.familyId == widget.family)
          .toList();
      _grants = grants.items;
      if (inspect != null &&
          _grants.any((g) => g.grantId == inspect.grantId && _live(g))) {
        _view = view;
        _visible = inspect.grantId;
      }
      _schedule();
    } on ApiFailure catch (failure) {
      if (!mounted || revision != _revision) return;
      if (failure.code == 'sign_in_required') {
        context.go('/');
        return;
      }

      if (failure.code == 'network') {
        try {
          await readOffline();
        } on PlatformException {
          cached = [];
        }
      } else {
        cached = [];
      }
      _message = switch (failure.code) {
        'draft_unavailable' => '原授权已失效，未补交。请刷新核对。',
        'network' => '网络连接中断，请刷新核对最新结果。',
        'care_expired' || 'care_inactive' => '不在授权时段内，请刷新确认。',
        'care_overlap' => '这一时段已有同类照护邀请，请刷新核对。',
        'roster_changed' => '成员有变化，请刷新后重新选择。',
        'care_read_only' => '这份授权只允许查看。',
        _ => '暂时无法使用这份授权，请刷新核对。',
      };
    } on PlatformException {
      if (mounted && revision == _revision) _message = '请解锁设备后重试。';
    } finally {
      if (mounted && revision == _revision) {
        if (_message != null) {
          if (cached.isEmpty) _timer?.cancel();
          _options = [];
          _grants = [];
          if (_scroll.hasClients) _scroll.jumpTo(0);
        }
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _invite(CareOption child) async {
    final request = await Navigator.of(context).push<CareRequest>(
      MaterialPageRoute(builder: (_) => CareForm(child: child)),
    );
    if (current && request != null) {
      await _load(action: (repo) => repo.invite(request));
    }
  }

  Future<void> _decide(CareInvitation grant, bool accept) async {
    final word = accept ? '接受' : '拒绝';
    final agree = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text('$word这份照护邀请？'),
        content: Text(
          '${grant.familyName} · ${grant.senderName}邀请你\n${_summary(grant)}\n\n不会取得其他类别、代管或转授权限。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('返回'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text('确认$word'),
          ),
        ],
      ),
    );
    if (mounted && agree == true) {
      await _load(action: (repo) => repo.decide(grant, accept));
    }
  }

  String _summary(CareInvitation g) =>
      '${g.childName} · ${categoryTitle(g.category)} · ${accessTitle(g.access)}\n可读 · ${historyLabel(g.historyMs, g.startsAt)} 至 ${careTime(g.endsAt)}\n可操作 · ${careTime(g.startsAt)} 至 ${careTime(g.endsAt)}\n${g.role == 'temporary' ? '临时照护' : '长辈邀请'}尾号 ${g.invitationTail}';

  Widget _panel(List<Widget> children) => Container(
    margin: const EdgeInsets.only(bottom: 16),
    padding: const EdgeInsets.all(18),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(22),
      color: Colors.white,
      border: Border.all(color: Leaf.line),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    ),
  );

  Widget _feeding(CareInvitation g) => TextButton(
    onPressed: () => Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => FeedingPage(
          ref.read(identityProvider),
          g.direction == 'sent' ? 'preview:${g.grantId}' : g.grantId,
          '${g.direction == 'sent' ? '接班人预览 · ${g.recipientName} · ' : ''}${g.familyName} · ${g.childName} · ${g.invitationTail}',
          write: _ready(g) && g.direction == 'received' && g.access == 'record',
          endsAt: DateTime.parse(g.endsAt),
        ),
      ),
    ),
    child: Text(g.direction == 'sent' ? '按接班人身份预览' : '喂养记录'),
  );

  Widget _sleep(CareInvitation g) => TextButton(
    onPressed: () => Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => SleepPage(
          ref.read(identityProvider),
          g.direction == 'sent' ? 'preview:${g.grantId}' : g.grantId,
          '${g.direction == 'sent' ? '接班人预览 · ${g.recipientName} · ' : ''}${g.familyName} · ${g.childName} · ${g.invitationTail}',
          write: _ready(g) && g.direction == 'received' && g.access == 'record',
          endsAt: DateTime.parse(g.endsAt),
        ),
      ),
    ),
    child: Text(g.direction == 'sent' ? '按接班人身份预览' : '睡眠记录'),
  );

  Widget _card(CareInvitation g) {
    final mine = g.direction == 'sent';
    final now = DateTime.now();
    final started = !now.isBefore(DateTime.parse(g.startsAt));
    final elapsed = !now.isBefore(DateTime.parse(g.endsAt));
    final active = g.status == 'accepted' && started && !elapsed;
    final name = mine
        ? '${g.recipientName} · ${roleTitle(g.role)}'
        : '${g.senderName}邀请你';
    final status = switch (g.status) {
      'declined' => '已拒绝',
      'revoked' => '已撤销',
      'expired' => '已到期',
      'stale' => '已失效',
      _ when elapsed => '已到期',
      'pending' when g.claimUntil.isNotEmpty => '等待对方领码',
      'pending' => mine ? '等待对方接受' : '等待你确认',
      'accepted' =>
        started && _ready(g)
            ? (g.historyMs == 0 ? '照护中' : '已接手 · 照护中')
            : '已接受 · 待交接',
      _ => '不可用',
    };
    final view = _visible == g.grantId ? _view : null;
    final sleep = g.category == 'sleep';
    return _panel([
      if (active &&
          g.takenAt.isNotEmpty &&
          g.relationId.isNotEmpty &&
          g.role != 'temporary') ...[
        DelegatedPurchase(key: ValueKey(g.grantId), grant: g),
        ExchangeShare(key: ValueKey(('gift', g.grantId)), grant: g),
      ],
      if (active ||
          (mine &&
              !elapsed &&
              (g.status == 'pending' || g.status == 'accepted'))) ...[
        sleep ? _sleep(g) : _feeding(g),
        if (g.role != 'temporary' && (sleep || g.category == 'food'))
          OutlinedButton(
            onPressed: () async {
              await Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => Checklist(ref.read(identityProvider), g),
                ),
              );
              if (current) await _load();
            },
            child: const Text('筛选交班清单'),
          ),
      ],
      Row(
        children: [
          Mark(sleep ? Icons.bedtime_outlined : Icons.restaurant_outlined),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '${g.familyName} · $status',
              style: const TextStyle(
                color: Color(0xFF335E47),
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
      const SizedBox(height: 8),
      Text(
        name,
        style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
      ),
      const SizedBox(height: 6),
      if (g.claimUntil.isNotEmpty) Text('确认码有效至 ${careTime(g.claimUntil)}'),
      Text(_summary(g), style: const TextStyle(height: 1.7, fontSize: 15)),
      const SizedBox(height: 10),
      if (g.revokedAt.isNotEmpty) Text('撤销时间 · ${careTime(g.revokedAt)}'),
      if (mine && !elapsed && (g.status == 'pending' || g.status == 'accepted'))
        TextButton(
          onPressed: _busy ? null : () => _revoke(g),
          child: Text(g.status == 'pending' ? '撤回照护邀请' : '撤销照护'),
        ),
      if (!mine && g.status == 'pending' && !elapsed) ...[
        FilledButton(
          onPressed: _busy ? null : () => _decide(g, true),
          child: const Text('接受照护'),
        ),
        TextButton(
          onPressed: _busy ? null : () => _decide(g, false),
          child: const Text('拒绝照护'),
        ),
      ],
      if (active && !_ready(g) && !mine) ...[
        const Text('请先核对实记，待办请与家人另行确认。'),
        FilledButton(
          onPressed: _busy ? null : () => _load(action: (repo) => repo.take(g)),
          child: const Text('确认接手'),
        ),
      ],
      if (g.takenAt.isNotEmpty) Text('接手时间 · ${careTime(g.takenAt)}'),
      if (active && _ready(g) && view == null)
        OutlinedButton(
          onPressed: _busy ? null : () => _load(inspect: g),
          child: const Text('查看照护示例'),
        ),
      if (active && view != null) ...[
        const Divider(),
        Text(
          sleep ? '示例 · 午睡 40 分钟' : '示例 · 午餐南瓜粥',
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
        ),
        for (final item in view.samples)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Text(
              '${item.childName} · ${sleep ? "午睡" : "午餐"}（模拟）\n记录人 · ${item.authorName}\n发生 · ${careTime(item.occurredMs == 0 ? item.recordedAt : DateTime.fromMillisecondsSinceEpoch(item.occurredMs).toIso8601String())}\n提交 · ${careTime(item.recordedAt)}',
            ),
          ),
        if (!mine && g.access == 'record')
          FilledButton(
            onPressed: _busy || _draft != null ? null : () => _record(g),
            child: Text(sleep ? '代记一次午睡' : '代记一次午餐'),
          ),
        TextButton(
          onPressed: () => setState(() {
            _visible = null;
            _view = null;
          }),
          child: const Text('收起示例'),
        ),
      ],
    ]);
  }

  @override
  Widget build(BuildContext context) {
    if (!current) return const Scaffold(body: Text('账号已变化，请重新打开'));
    ref.watch(careProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('照护权限'),
        actions: [
          IconButton(
            onPressed: _busy ? null : () => _load(),
            icon: const Icon(Icons.refresh),
            tooltip: '刷新照护权限',
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: SingleChildScrollView(
          controller: _scroll,
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 40),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 540),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_busy) const LinearProgressIndicator(),
                  if (legacy && current)
                    const Text('另有未分家的草稿，请到账号的「照护草稿」核对原授权。'),
                  if (_message case final message?)
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        message,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                  if (!_busy &&
                      _message == null &&
                      _grants.isEmpty &&
                      _options.isEmpty)
                    const Surface(
                      padding: 26,
                      child: Column(
                        children: [
                          Mark(Icons.event_available_outlined),
                          SizedBox(height: 12),
                          Text(
                            '目前没有可安排的照护或收到的邀请。',
                            style: Leaf.caption,
                            textAlign: TextAlign.center,
                          ),
                        ],
                      ),
                    ),
                  if (!_busy && _draft == null && cached.isNotEmpty) ...[
                    const Text('本机上次授权可能已变，仅可暂存待核验草稿'),
                    for (final g in cached)
                      if (_live(g))
                        g.category == 'sleep' ? _sleep(g) : _feeding(g),
                    for (final g in cached)
                      if (_live(g))
                        TextButton(
                          onPressed: () => _record(g, offline: true),
                          child: Text(
                            '暂存${categoryTitle(g.category)} · ${g.familyName} · ${g.childName} · ${g.invitationTail}',
                          ),
                        ),
                  ],
                  if (_draft != null && !_busy)
                    _panel([
                      Text(
                        '待核验草稿 · ${_draft!.label} · ${careTime(DateTime.fromMillisecondsSinceEpoch(_draft!.occurredMs).toIso8601String())}。联网补交前会重新检查原授权。',
                      ),
                      FilledButton(
                        onPressed: _resubmit,
                        child: const Text('核对后补交'),
                      ),
                      TextButton(onPressed: discard, child: const Text('放弃补交')),
                    ]),
                  OutlinedButton(
                    onPressed: _busy
                        ? null
                        : () async {
                            await Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => TemporaryCare(
                                  ref.read(identityProvider),
                                  family: widget.family,
                                ),
                              ),
                            );
                            if (current) await _load();
                          },
                    child: const Text('临时照护'),
                  ),
                  OutlinedButton(
                    onPressed: _busy
                        ? null
                        : () => Navigator.push(
                            context,
                            MaterialPageRoute<void>(
                              builder: (_) => ObjectCards(
                                ref.read(identityProvider),
                                widget.family,
                              ),
                            ),
                          ),
                    child: const Text('实物认知卡'),
                  ),
                  OutlinedButton(
                    onPressed: _busy
                        ? null
                        : () => Navigator.push(
                            context,
                            MaterialPageRoute<void>(
                              builder: (_) => FamilyActivities(
                                ref.read(identityProvider),
                                widget.family,
                              ),
                            ),
                          ),
                    child: const Text('亲子活动库'),
                  ),
                  if (_grants.any((g) => g.status == 'pending'))
                    const Section('待确认的照护'),
                  for (final grant in _grants.where(
                    (g) => g.status == 'pending',
                  ))
                    _card(grant),
                  if (_grants.any((g) => g.status == 'accepted'))
                    const Section('已接受的照护'),
                  for (final grant in _grants.where(
                    (g) => g.status == 'accepted',
                  ))
                    _card(grant),
                  if (_options.isNotEmpty) const Section('安排照护'),
                  for (final child in _options)
                    _panel([
                      Text('${child.familyName} · 档案 ${child.childNumber}'),
                      OutlinedButton(
                        onPressed: _busy ? null : () => _sleepFor(child),
                        child: Text('记录${child.childName}的睡眠'),
                      ),
                      const SizedBox(height: 8),
                      FilledButton(
                        onPressed: _busy ? null : () => _invite(child),
                        child: Text('为${child.childName}安排照护'),
                      ),
                    ]),
                  if (_grants.any(
                    (g) => g.status != 'accepted' && g.status != 'pending',
                  ))
                    const Section('已结束的照护'),
                  for (final grant in _grants.where(
                    (g) => g.status != 'pending' && g.status != 'accepted',
                  ))
                    _card(grant),
                  if (!_busy)
                    const Padding(
                      padding: EdgeInsets.only(top: 14),
                      child: Text(
                        '换班时先核对记录，再确认接手。照护权限到期后自动失效。',
                        style: Leaf.caption,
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

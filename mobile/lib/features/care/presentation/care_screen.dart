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

class CareScreen extends ConsumerStatefulWidget {
  const CareScreen({super.key});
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
  ({String grantId, String category, String requestId})? _draft;

  bool _live(CareInvitation g) {
    final now = DateTime.now();
    return g.status == 'accepted' &&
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
        final result = await ref.read(careProvider).grants();
        if (!mounted || revision != _revision) return;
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

  Future<void> _record(CareInvitation grant) async {
    if (_busy || _draft != null) return;
    final id = const Uuid().v4();
    _draft = (grantId: grant.grantId, category: grant.category, requestId: id);
    await _load(
      action: (repo) async {
        final result = await repo.record(grant, id);
        if (_draft?.requestId == id) _draft = null;
        return result;
      },
      inspect: grant,
      writing: true,
    );
  }

  Future<void> _resubmit() async {
    final draft = _draft;
    if (_busy || draft == null) return;
    await _load(
      action: (repo) async {
        final revision = _revision;
        final fresh = await repo.grants();
        if (!mounted || revision != _revision) {
          throw const ApiFailure('network');
        }
        for (final g in fresh.items) {
          if (g.grantId != draft.grantId ||
              g.category != draft.category ||
              g.direction != 'received' ||
              g.access != 'record' ||
              !_live(g)) {
            continue;
          }
          final result = await repo.record(g, draft.requestId);
          if (_draft == draft) _draft = null;
          return result;
        }
        throw const ApiFailure('draft_unavailable');
      },
      writing: true,
    );
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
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

  Future<void> _load({
    Future<Object> Function(CareRepository)? action,
    CareInvitation? inspect,
    bool writing = false,
  }) async {
    if (_busy) return;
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
      if (action != null) await action(repo);
      final grants = await repo.grants();
      final options = await repo.options();
      final view = inspect == null ? null : await repo.view(inspect);
      if (!mounted || revision != _revision) return;
      _options = options.items;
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
      if (writing && failure.code != 'network') _draft = null;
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
          _timer?.cancel();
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
    if (mounted && request != null) {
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
      '${g.childName} · ${categoryTitle(g.category)} · ${accessTitle(g.access)}\n${careTime(g.startsAt)} 至 ${careTime(g.endsAt)}\n长辈邀请尾号 ${g.invitationTail}';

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
      'pending' => mine ? '等待对方接受' : '等待你确认',
      'accepted' => started ? '照护中' : '已接受，尚未开始',
      _ => '不可用',
    };
    final view = _visible == g.grantId ? _view : null;
    final sleep = g.category == 'sleep';
    return _panel([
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
      if (active && view == null)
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
              '${item.childName} · ${sleep ? "午睡" : "午餐"}（模拟）\n记录人 · ${item.authorName}\n${careTime(item.recordedAt)}',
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
                  const Note(
                    Icons.volunteer_activism_outlined,
                    '长辈接受后才能在约定时段内查看或代记指定项目。当前仅使用虚构示例。',
                    title: '照护需要单独授权',
                    tint: Leaf.blush,
                    tone: Leaf.clay,
                  ),
                  if (_busy) const LinearProgressIndicator(),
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
                  if (_draft != null && !_busy)
                    _panel([
                      const Text('有一条模拟代记待核对。补交前会重新检查原授权。离开此页将清除这条临时请求。'),
                      FilledButton(
                        onPressed: _resubmit,
                        child: const Text('核对后补交'),
                      ),
                      TextButton(
                        onPressed: () => setState(() => _draft = null),
                        child: const Text('放弃补交'),
                      ),
                    ]),
                  for (final child in _options)
                    _panel([
                      Text('${child.familyName} · 档案 ${child.childNumber}'),
                      const SizedBox(height: 8),
                      FilledButton(
                        onPressed: _busy ? null : () => _invite(child),
                        child: Text('为${child.childName}安排照护'),
                      ),
                    ]),
                  for (final grant in _grants) _card(grant),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

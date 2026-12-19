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
  Timer? _timer;
  int _revision = 0;
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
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
  }) async {
    if (_busy) return;
    final revision = ++_revision;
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
          DateTime.now().isBefore(DateTime.parse(inspect.endsAt))) {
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
      _message = switch (failure.code) {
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
      '${g.childName} · ${categoryTitle(g.category)} · ${accessTitle(g.access)}\n${careTime(g.startsAt)} 至 ${careTime(g.endsAt)}';

  Widget _panel(List<Widget> children) => Container(
    margin: const EdgeInsets.only(bottom: 16),
    padding: const EdgeInsets.all(18),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(22),
      color: const Color(0xFFE6EEDC),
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
      Text(
        '${g.familyName} · $status',
        style: const TextStyle(
          color: Color(0xFF335E47),
          fontWeight: FontWeight.bold,
        ),
      ),
      const SizedBox(height: 8),
      Text(
        name,
        style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
      ),
      const SizedBox(height: 6),
      Text(_summary(g), style: const TextStyle(height: 1.7, fontSize: 15)),
      const SizedBox(height: 10),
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
            onPressed: _busy
                ? null
                : () {
                    final id = const Uuid().v4();
                    _load(action: (repo) => repo.record(g, id), inspect: g);
                  },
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
                  const Text(
                    '照护需要单独授权',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 24),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    '长辈接受后才能在约定时段内查看或代记指定项目。当前仅使用虚构示例。',
                    style: TextStyle(height: 1.6, fontSize: 15),
                  ),
                  const SizedBox(height: 18),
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
                    const Text('目前没有可安排的照护或收到的邀请。'),
                  for (final child in _options)
                    _panel([
                      Text(child.familyName),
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

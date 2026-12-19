import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../../../api/client.g.dart';
import '../../../api/transport.dart';
import '../data/invitation_repository.dart';

class InvitationsScreen extends ConsumerStatefulWidget {
  const InvitationsScreen({super.key});

  @override
  ConsumerState<InvitationsScreen> createState() => _InvitationsScreenState();
}

class _InvitationsScreenState extends ConsumerState<InvitationsScreen> {
  final _id = TextEditingController();
  List<PartnerInvitation> _items = [];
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
      await work(ref.read(invitationProvider));
    } on ApiFailure catch (failure) {
      if (!mounted) return;
      if (failure.code == 'sign_in_required') {
        context.go('/');
        return;
      }
      _error = switch (failure.code) {
        'self_invitation' => '不能邀请自己，请核对对方的秧秧 ID。',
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
    _items = await repo.list();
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

  void _send(Profile candidate) {
    _run((repo) async {
      final result = await repo.send(candidate.yangyangId, _requestId);
      if (!mounted) return;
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
        title: const Text('伴侣邀请'),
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
          padding: const EdgeInsets.fromLTRB(22, 22, 22, 40),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 450),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (candidate == null) ...[
                    const Text('邀请伴侣一起建家', style: _title),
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
                    if (_items.isEmpty && _error == null)
                      const Padding(
                        padding: EdgeInsets.only(top: 42),
                        child: Text(
                          '目前没有伴侣邀请',
                          style: _note,
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ..._section('received', '收到的邀请'),
                    ..._section('sent', '发出的邀请'),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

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
        status: direction == 'sent' ? '等待对方确认' : '等待你确认',
      );
    }
  }
}

const _title = TextStyle(fontSize: 24, fontWeight: FontWeight.w700);
const _note = TextStyle(fontSize: 15, height: 1.6, color: Color(0xFF526754));

class _PartnerCard extends StatelessWidget {
  const _PartnerCard({required this.partner, this.status});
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

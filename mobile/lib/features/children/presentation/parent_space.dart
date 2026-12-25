import 'package:yangyang/app/design.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../../../api/transport.dart';
import '../data/parent_repository.dart';

class ParentSpace extends ConsumerStatefulWidget {
  const ParentSpace({super.key});
  @override
  ConsumerState<ParentSpace> createState() => _ParentSpaceState();
}

class _ParentSpaceState extends ConsumerState<ParentSpace> {
  SoloParentInbox? _box;
  bool _busy = false;
  String? _error;
  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh({ParentNotice? notice, String? decision}) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final repo = ref.read(parentRepositoryProvider);
    try {
      if (notice != null) {
        final result = await repo.decide(notice, decision!);
        if (!mounted) return;
        final message = switch (result.status) {
          'declined' => '已拒绝，原有权限不变。',
          'pending' => '已提交，等待确认',
          'accepted' => notice.kind == 'parent' ? '亲子关系已确认' : '已开启共同代管',
          _ => '邀请已失效',
        };
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(message)));
      }
      _box = await repo.inbox();
    } on ApiFailure catch (e) {
      if (!mounted) return;
      if (e.code == 'sign_in_required') {
        context.go('/');
        return;
      }
      _box = null;
      _error = e.code == 'network' ? '暂未收到结果，请刷新核对。' : '邀请状态或权限已变化，请刷新核对。';
    } on PlatformException {
      _error = '请解锁设备后重试。';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _start() async {
    await context.push<bool>('/start-family');
    if (mounted) await _refresh();
  }

  Widget _action(
    SoloParentItem item,
    String label,
    String decision,
    String confirm,
    String detail,
  ) {
    return OutlinedButton(
      onPressed: _busy
          ? null
          : () async {
              final ok = await showDialog<bool>(
                context: context,
                builder: (context) => AlertDialog(
                  scrollable: true,
                  title: Text('${item.childName} · $label'),
                  content: Text(
                    '${item.familyName}\n${item.sender.nickname}  ${item.sender.yangyangId}\n\n$detail',
                    style: _body,
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('取消'),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.pop(context, true),
                      child: Text(confirm),
                    ),
                  ],
                ),
              );
              if (mounted && ok == true) {
                await _refresh(notice: item.notice, decision: decision);
              }
            },
      child: Text(label),
    );
  }

  Widget _card(SoloParentItem item) {
    final notice = item.notice;
    final linked = item.status == 'accepted';
    final parent = notice.kind == 'parent';
    final end = DateTime.parse(notice.expiresAt).toLocal();
    const detail =
        '确认后将加入孩子原来的小家，家人可以看到你的昵称、秧秧 ID 和亲子关系。不建立伴侣关系，不自动开通代管，也不共享私人记录。';
    return Container(
      margin: const EdgeInsets.only(bottom: 20),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: linked ? const Color(0xFFE6EEDC) : Colors.white,
        borderRadius: BorderRadius.circular(22),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            linked
                ? '你是${item.childName}的${item.confirmedRole == 'mother' ? '妈妈' : '爸爸'}'
                : '${item.childName} · ${parent ? '亲子邀请' : '共同代管邀请'}',
            style: _heading,
          ),
          const SizedBox(height: 10),
          Text(
            '${item.familyName} · ${item.sender.nickname}\n${item.sender.yangyangId}',
            style: _body,
          ),
          const SizedBox(height: 12),
          if (linked)
            const Text('共同代管需另行确认。', style: _body)
          else ...[
            Text(
              '有效至 ${end.year} 年 ${end.month} 月 ${end.day} 日 ${end.hour}:${end.minute.toString().padLeft(2, '0')}',
              style: _body,
            ),
            const SizedBox(height: 12),
            if (parent) ...[
              const Text('只确认与孩子的关系，不建立伴侣关系，也不会自动获得代管权。', style: _body),
              Wrap(
                spacing: 12,
                children: [
                  _action(item, '我是妈妈', 'mother', '确认亲子关系', detail),
                  _action(item, '我是爸爸', 'father', '确认亲子关系', detail),
                ],
              ),
            ] else ...[
              const Text('只维护孩子的基础资料。受邀人接受和全部监护人确认后才生效。', style: _body),
              if (notice.recipientAgreed)
                const Text('已接受，等待监护确认。')
              else
                _action(
                  item,
                  '参与代管',
                  'accept_joint',
                  '同意参与代管',
                  '仅维护基础资料，不获得登录和换绑权限。',
                ),
              if (notice.canReview) ...[
                const Divider(),
                const Text('请另以监护人身份核对本次代管。'),
                _action(item, '同意代管', 'approve', '确认同意', '以监护人身份同意本人参与代管。'),
                _action(item, '不同意', 'oppose', '确认不同意', '本次申请停止，已有关系保持不变。'),
              ],
            ],
            if (!notice.recipientAgreed)
              _action(item, '拒绝邀请', 'decline', '确认拒绝', '已有关系保持不变。'),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(parentRepositoryProvider);
    final box = _box;
    return Scaffold(
      appBar: AppBar(
        title: const Text('亲子邀请'),
        systemOverlayStyle: SystemUiOverlayStyle.dark,
        scrolledUnderElevation: 0,
        actions: [
          IconButton(
            onPressed: _busy ? null : _refresh,
            tooltip: '刷新邀请',
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(22, 18, 22, 40),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 450),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_busy) const LinearProgressIndicator(),
                  if (_error case final error?)
                    Semantics(
                      liveRegion: true,
                      child: Text(error, style: _body),
                    ),
                  if (box != null) ...[
                    if (box.items.isEmpty)
                      const Note(Icons.mail_outline_rounded, '暂无亲子邀请')
                    else ...[
                      if (box.items.any((item) => item.status != 'accepted'))
                        const Section('待确认'),
                      for (final item in box.items.where(
                        (item) => item.status != 'accepted',
                      ))
                        _card(item),
                      if (box.items.any((item) => item.status == 'accepted'))
                        const Section('已确认'),
                      for (final item in box.items.where(
                        (item) => item.status == 'accepted',
                      ))
                        _card(item),
                    ],
                    if (box.hasHome) ...[
                      FilledButton(
                        onPressed: _busy ? null : () => context.pop(),
                        child: const Text('查看我的小家'),
                      ),
                    ] else ...[
                      const Text('为孩子建一个小家', style: _heading),
                      const SizedBox(height: 10),
                      const Text('孩子已有档案？请建档人邀请你。', style: _body),
                      const SizedBox(height: 20),
                      FilledButton(
                        onPressed: _busy ? null : _start,
                        child: const Text('为孩子建家'),
                      ),
                    ],
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

const _heading = TextStyle(fontSize: 22, fontWeight: FontWeight.bold);
const _body = TextStyle(fontSize: 16, height: 1.55, color: Leaf.soft);

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';
import 'package:yangyang/app/design.dart';

import '../../../api/client.g.dart';
import '../../../api/transport.dart';
import '../data/invitation_repository.dart';
import 'face_card.dart';
import 'invitation_widgets.dart';

class InviteForm extends ConsumerStatefulWidget {
  const InviteForm({required this.receive, required this.owner, super.key});
  final bool receive;
  final String owner;
  @override
  ConsumerState<InviteForm> createState() => _InviteFormState();
}

class _InviteFormState extends ConsumerState<InviteForm> {
  final _id = TextEditingController();
  bool _busy = false;
  Profile? _candidate;
  String? _error;
  late String _request;
  @override
  void dispose() {
    _id.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    final id = _id.text.trim().toUpperCase();
    if (!RegExp(r'^YY[0-9]{10}$').hasMatch(id) || id == widget.owner) {
      setState(
        () => _error = id == widget.owner
            ? '这是你自己的 ID，请填写对方的秧秧 ID。'
            : '请填写 YY 开头、后接 10 位数字的完整 ID。',
      );
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final repo = ref.read(invitationProvider);
      final candidate = _candidate;
      if (candidate == null) {
        final person = await repo.lookup(id);
        if (!mounted || _id.text.trim().toUpperCase() != id) return;
        _candidate = person;
        _request = const Uuid().v4();
      } else {
        final sent = await repo.send(candidate.yangyangId, _request);
        if (mounted) Navigator.pop(context, sent);
      }
    } on ApiFailure catch (e) {
      if (!mounted) return;
      if (e.code == 'sign_in_required') {
        context.go('/');
        return;
      }
      _error = switch (e.code) {
        'self_invitation' => '不能邀请自己，请核对对方的秧秧 ID。',
        'already_partners' => '你们已是伴侣，请返回查看小家。',
        'already_invited' => '你已发送过邀请，请等待对方确认。',
        'partner_unavailable' => '请核对完整 ID。双方须成年并结束代管才能建家。',
        'network' => '暂时无法连接。可重试或返回刷新核对结果。',
        _ => '操作未完成，请刷新后重试。',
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
    final person = _candidate;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.receive
              ? '接收邀请'
              : person == null
              ? '邀请伴侣'
              : '核对身份',
        ),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (person == null) ...[
                if (!widget.receive)
                  Surface(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Text('对方的秧秧 ID', style: Leaf.title),
                        const SizedBox(height: 14),
                        TextField(
                          controller: _id,
                          enabled: !_busy,
                          textCapitalization: TextCapitalization.characters,
                          autocorrect: false,
                          enableSuggestions: false,
                          onSubmitted: (_) => _submit(),
                          decoration: InputDecoration(
                            hintText: 'YY 开头，后接 10 位数字',
                            errorText: _error,
                          ),
                        ),
                        const SizedBox(height: 15),
                        FilledButton(
                          onPressed: _busy ? null : _submit,
                          child: const Text('核对身份'),
                        ),
                      ],
                    ),
                  ),
                Section(widget.receive ? '选择接收方式' : '其他邀请方式'),
                IgnorePointer(
                  ignoring: _busy,
                  child: FaceCard(
                    receiveOnly: widget.receive,
                    refresh: () => Navigator.pop(context, true),
                  ),
                ),
                if (widget.receive)
                  const Padding(
                    padding: EdgeInsets.only(top: 20),
                    child: Text(
                      '提交后，对方将核对你的昵称和秧秧 ID。收到正式邀请并接受后，才会建立小家。',
                      style: Leaf.caption,
                    ),
                  ),
              ] else ...[
                PartnerCard(person),
                const SizedBox(height: 20),
                Text('邀请${person.nickname}成为伴侣？', style: Leaf.title),
                const SizedBox(height: 10),
                const Text(
                  '对方同意后，你们会一起新建一个小家。已有家庭会保留，不会合并。私人记录不会自动共享。沿用原账号和档案，不用先收礼或导出。原家成员、历史附件和授权不会带入新家。',
                  style: Leaf.caption,
                ),
                if (_error case final message?)
                  Text(message, style: const TextStyle(color: Leaf.clay)),
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: _busy ? null : _submit,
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
              if (_busy) const LinearProgressIndicator(),
            ],
          ),
        ),
      ),
    );
  }
}

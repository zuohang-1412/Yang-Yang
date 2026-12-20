import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../../api/client.g.dart';
import '../../../api/transport.dart';
import '../../identity/data/identity_repository.dart';

class FaceCard extends ConsumerStatefulWidget {
  const FaceCard({super.key, required this.refresh});
  final VoidCallback refresh;
  @override
  ConsumerState<FaceCard> createState() => _FaceState();
}

class _FaceState extends ConsumerState<FaceCard> {
  String code = '', note = '';
  Profile? peer;
  bool busy = false;
  Future<void> run(String action, {String? scanned}) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      final response = await ref
          .read(identityProvider)
          .authenticated(
            (api, token) => api.faceCode(
              FaceAction(
                action: action,
                relation: 'partner_new_home',
                code: scanned ?? code,
                expected: peer?.yangyangId ?? '',
              ),
              token,
            ),
          );
      if (!mounted) return;
      peer = response.peer.firstOrNull;
      note = switch (action) {
        'issue' => '仅给当面的伴侣扫码，5 分钟内有效。请勿转发。',
        'check' => peer == null ? '还没有人扫码，请稍后再核对。' : '请当面核对扫码人的昵称和完整 ID。',
        'claim' => '已扫码。请让对方核对后发送邀请，再刷新邀请并决定是否接受。',
        'send' => '已发送，等待对方接受。',
        _ => '二维码已作废。',
      };
      if (action != 'check') code = response.code;
      if (action == 'send' || action == 'cancel') {
        peer = null;
        widget.refresh();
      }
    } on ApiFailure catch (e) {
      if (!mounted) return;
      note = switch (e.code) {
        'face_unavailable' => '二维码已过期、已使用或账号不符，请重新出示。',
        'already_invited' || 'already_partners' => '已有邀请或已是伴侣，请刷新查看。',
        _ => '操作未完成，请检查网络和登录状态后重试。',
      };
      if (e.code == 'face_unavailable') {
        code = '';
        peer = null;
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> scan() async {
    bool done = false;
    final value = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (ctx) => Scaffold(
          appBar: AppBar(title: const Text('扫描伴侣建家码')),
          body: MobileScanner(
            errorBuilder: (_, _) =>
                const Center(child: Text('无法使用相机，请检查权限或改用秧秧 ID。')),
            onDetect: (capture) {
              final raw = capture.barcodes.firstOrNull?.rawValue;
              if (done ||
                  raw == null ||
                  ModalRoute.of(ctx)?.isCurrent != true) {
                return;
              }
              done = true;
              Navigator.pop(ctx, raw);
            },
          ),
        ),
      ),
    );
    if (!mounted || value == null) return;
    if (!RegExp(r'^YYP1-[A-Za-z0-9_-]{43}$').hasMatch(value)) {
      setState(() => note = '请扫描秧秧伴侣建家码。');
      return;
    }
    await run('claim', scanned: value);
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      const Text('当面邀请 · 伴侣一起新建两人小家，不加入已有家庭。双方同意才生效。'),
      if (note.isNotEmpty) Text(note),
      if (peer case final person?)
        Text('${person.nickname} · ${person.yangyangId}'),
      if (code.isEmpty)
        Wrap(
          children: [
            TextButton(
              onPressed: busy ? null : () => run('issue'),
              child: const Text('出示伴侣建家码'),
            ),
            TextButton(onPressed: busy ? null : scan, child: const Text('扫一扫')),
          ],
        )
      else ...[
        if (peer == null)
          QrImageView(data: code, size: 210, backgroundColor: Colors.white),
        FilledButton(
          onPressed: busy ? null : () => run(peer == null ? 'check' : 'send'),
          child: Text(peer == null ? '核对扫码人' : '确认是本人，发送伴侣邀请'),
        ),
        TextButton(
          onPressed: busy ? null : () => run('cancel'),
          child: const Text('作废二维码'),
        ),
      ],
    ],
  );
}

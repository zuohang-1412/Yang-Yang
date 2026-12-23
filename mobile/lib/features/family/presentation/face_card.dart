import 'package:yangyang/app/design.dart';
import 'package:share_plus/share_plus.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../../api/client.g.dart';
import '../../../api/transport.dart';
import '../../identity/data/identity_repository.dart';

class FaceCard extends ConsumerStatefulWidget {
  const FaceCard({super.key, required this.refresh, this.receiveOnly});
  final bool? receiveOnly;
  final VoidCallback refresh;
  @override
  ConsumerState<FaceCard> createState() => _FaceState();
}

class _FaceState extends ConsumerState<FaceCard> {
  String code = '', note = '';
  Profile? peer;
  bool get pairing => code.length == 10;
  bool sharing = false;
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
        'pair' => '仅发给伴侣，5 分钟内有效。保留此页以便核对或撤回。',
        'issue' =>
          sharing ? '请在 5 分钟内私发给一人，保留此页以便核对或撤回。' : '仅给当面的伴侣扫码，5 分钟内有效。请勿转发。',
        'check' =>
          pairing
              ? (peer == null ? '等待对方输入短码。' : '请核对伴侣的头像、昵称和完整 ID。')
              : sharing
              ? (peer == null ? '等待对方登录并提交链接。' : '请核对接收人的昵称和完整 ID。')
              : peer == null
              ? '还没有人扫码，请稍后再核对。'
              : '请当面核对扫码人的昵称和完整 ID。',
        'claim' => '已提交账号。请让对方核对后发送邀请，再刷新邀请并决定是否接受。',
        'send' => '已发送，等待对方接受。',
        _ => '邀请凭据已作废。',
      };
      if (action != 'check') code = response.code;
      if (action == 'send' || action == 'cancel') {
        peer = null;
        widget.refresh();
      }
    } on ApiFailure catch (e) {
      if (!mounted) return;
      note = switch (e.code) {
        'face_unavailable' => '邀请凭据已过期、已使用或账号不符，请重新生成。',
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

  Future<void> receive({bool short = false}) async {
    String input = '';
    final value = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(short ? '输入伴侣的配对码' : '接收伴侣建家邀请'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('提交后对方可核对你的昵称和秧秧 ID。收到正式邀请后可接受或拒绝。'),
            TextField(
              autocorrect: false,
              enableSuggestions: false,
              onChanged: (v) => input = v,
              decoration: InputDecoration(
                hintText: short ? '10 位配对码' : '粘贴专属邀请链接',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, input),
            child: const Text('提交账号'),
          ),
        ],
      ),
    );
    if (!mounted || value == null) return;
    if (short) {
      final key = value.trim().toUpperCase();
      if (!RegExp(r'^[2-9A-HJ-NP-Z]{10}$').hasMatch(key)) {
        setState(() => note = '请核对 10 位配对码。');
        return;
      }
      await run('claim', scanned: key);
      return;
    }
    final raw = parseInvite(value);
    if (raw == null) {
      setState(() => note = '请粘贴完整的秧秧邀请链接。');
      return;
    }
    await run('claim', scanned: raw);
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
      const Text('伴侣一起新建两人小家，不加入已有家庭。双方同意才生效。', style: Leaf.caption),
      const SizedBox(height: 10),
      if (note.isNotEmpty) Text(note),
      if (peer case final person?)
        Column(
          children: [
            CircleAvatar(child: Image.asset('assets/sprout.png', width: 28)),
            Text('伴侣 · ${person.nickname} · ${person.yangyangId}'),
          ],
        ),
      if (code.isEmpty)
        LayoutBuilder(
          builder: (_, bounds) {
            final half =
                bounds.maxWidth >= 320 &&
                MediaQuery.textScalerOf(context).scale(14) < 17;
            Widget choice(IconData icon, String label, VoidCallback? tap) =>
                SizedBox(
                  width: half ? (bounds.maxWidth - 10) / 2 : bounds.maxWidth,
                  child: OutlinedButton.icon(
                    icon: Icon(icon, size: 18),
                    onPressed: tap,
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 11,
                      ),
                      textStyle: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    label: Text(label),
                  ),
                );
            return Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                if (widget.receiveOnly != true)
                  choice(
                    Icons.qr_code_rounded,
                    '出示伴侣建家码',
                    busy
                        ? null
                        : () {
                            sharing = false;
                            run('issue');
                          },
                  ),
                if (widget.receiveOnly != true)
                  choice(
                    Icons.ios_share_rounded,
                    '分享专属邀请链接',
                    busy
                        ? null
                        : () {
                            sharing = true;
                            run('issue');
                          },
                  ),
                if (widget.receiveOnly != false)
                  choice(
                    Icons.content_paste_rounded,
                    '粘贴邀请链接',
                    busy ? null : receive,
                  ),
                if (widget.receiveOnly != true)
                  choice(
                    Icons.pin_outlined,
                    '生成配对码',
                    busy
                        ? null
                        : () {
                            sharing = false;
                            run('pair');
                          },
                  ),
                if (widget.receiveOnly != false)
                  choice(
                    Icons.dialpad_rounded,
                    '输入配对码',
                    busy ? null : () => receive(short: true),
                  ),
                if (widget.receiveOnly != false)
                  choice(
                    Icons.qr_code_scanner_rounded,
                    '扫一扫',
                    busy ? null : scan,
                  ),
              ],
            );
          },
        )
      else ...[
        if (peer == null && sharing) InviteShare(link: invitePrefix + code),
        if (pairing)
          SelectableText(code, key: const ValueKey('pairCode'))
        else if (peer == null && !sharing)
          QrImageView(data: code, size: 210, backgroundColor: Colors.white),
        FilledButton(
          onPressed: busy ? null : () => run(peer == null ? 'check' : 'send'),
          child: Text(
            peer == null
                ? (pairing || sharing ? '核对接收人' : '核对扫码人')
                : '确认是本人，发送伴侣邀请',
          ),
        ),
        TextButton(
          onPressed: busy ? null : () => run('cancel'),
          child: Text(
            pairing
                ? '撤回配对码'
                : sharing
                ? '撤回链接'
                : '作废二维码',
          ),
        ),
      ],
    ],
  );
}

const invitePrefix = 'yangyang://invite/';
String? parseInvite(String input) {
  final value = input.trim();
  if (!value.startsWith(invitePrefix)) return null;
  final code = value.substring(invitePrefix.length);
  return RegExp(r'^YYP1-[A-Za-z0-9_-]{43}$').hasMatch(code) ? code : null;
}

class InviteShare extends StatelessWidget {
  const InviteShare({super.key, required this.link});
  final String link;
  @override
  Widget build(BuildContext context) => OutlinedButton(
    onPressed: () async {
      final box = context.findRenderObject()! as RenderBox;
      try {
        await SharePlus.instance.share(
          ShareParams(
            text: link,
            subject: '登录秧秧，打开家人页，选择扫码或输入邀请码后粘贴链接',
            sharePositionOrigin: box.localToGlobal(Offset.zero) & box.size,
          ),
        );
      } catch (_) {
        if (context.mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: Text('无法打开系统分享，请重试。')));
        }
      }
    },
    child: const Text('打开系统分享'),
  );
}

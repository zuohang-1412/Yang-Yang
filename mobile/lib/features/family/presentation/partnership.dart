import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../../anniversary.dart';
import '../../identity/data/identity_repository.dart';

class PartnershipPanel extends ConsumerStatefulWidget {
  const PartnershipPanel(this.id, this.name, this.refresh, {super.key});
  final String id, name;
  final Future<void> Function() refresh;
  @override
  ConsumerState<PartnershipPanel> createState() => _Panel();
}

class _Panel extends ConsumerState<PartnershipPanel> {
  PartnershipState? state;
  bool busy = false;
  String error = '';
  Future<void> run(String action) async {
    setState(() {
      busy = true;
      error = '';
    });
    try {
      final result = await ref
          .read(identityProvider)
          .authenticated(
            (api, token) => api.managePartnership(
              PartnershipAction(
                familyId: widget.id,
                action: action,
                rosterVersion: state?.rosterVersion ?? 0,
              ),
              token,
            ),
          );
      if (!mounted) return;
      setState(() => state = result);
      if (result.outgoing == 'ended') {
        final repo = ref.read(identityProvider);
        try {
          final owner = await repo.diaryOwner();
          if (owner != null) await checkArchive(repo, owner);
        } catch (_) {
          if (mounted) setState(() => error = '解除已生效，请联网打开纪念日核对本机回忆');
        }
      }
      if (mounted && action != 'preview') await widget.refresh();
    } catch (_) {
      if (mounted) {
        setState(() {
          state = null;
          error = '未能核实最新状态，请联网重新查看。';
        });
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(identityProvider);
    final s = state;
    return Column(
      children: [
        if (error.isNotEmpty) Text(error),
        TextButton(
          onPressed: busy ? null : () => run('preview'),
          child: const Text('查看伴侣共享与解除影响'),
        ),
        if (s != null)
          if (s.outgoing == 'ended')
            const Text('情侣关系已解除，双方伴侣共享已停止。')
          else ...[
            Text(
              '与${widget.name}的伴侣共享权限 · 我方${s.outgoing == 'active' ? '有效' : '已停止'}，对方${s.incoming == 'active' ? '有效' : '已停止'}',
            ),
            const Text('停止我的共享只关闭我向对方的共享、定位及相关 AI 使用，保留关系。已另存的内容无法远程收回。'),
            if (s.outgoing == 'active')
              OutlinedButton(
                onPressed: busy ? null : () => run('stop'),
                child: const Text('停止我的共享'),
              ),
            const Text(
              '解除无需对方同意，立即停止双方伴侣共享、定位和相关 AI 使用。双方和孩子仍在家中，亲子、代管不变。请另行核对长辈及独立授权。\n日记、健康和影像原件各自保留。共同相册停止新增，历史按有效授权查看。保留旧账，停止新增共同消费。未完待办由双方分别确认保留、转交或取消。纪念日转个人回忆，往事默认不推荐，新伴侣不继承。',
            ),
            FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      final ok = await showDialog<bool>(
                        context: context,
                        builder: (c) => AlertDialog(
                          title: Text('确认与${widget.name}解除情侣关系？'),
                          content: const Text('联网确认后立即生效，无法撤销。'),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.pop(c),
                              child: const Text('取消'),
                            ),
                            TextButton(
                              onPressed: () => Navigator.pop(c, true),
                              child: const Text('确认解除'),
                            ),
                          ],
                        ),
                      );
                      if (ok == true && mounted) await run('end');
                    },
              child: const Text('解除情侣关系'),
            ),
          ],
      ],
    );
  }
}

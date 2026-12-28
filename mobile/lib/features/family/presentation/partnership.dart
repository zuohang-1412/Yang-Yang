import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../../anniversary.dart';
import '../../shared_review.dart';
import '../../../app/design.dart';
import 'invitation_widgets.dart';
import '../../identity/data/identity_repository.dart';

class PartnershipPanel extends ConsumerStatefulWidget {
  const PartnershipPanel(
    this.id,
    this.name,
    this.refresh, {
    super.key,
    required this.homeName,
  });
  final String id, name, homeName;
  final Future<void> Function() refresh;
  @override
  ConsumerState<PartnershipPanel> createState() => _Panel();
}

class _Panel extends ConsumerState<PartnershipPanel> {
  bool busy = false;
  String error = '';
  Future<void> run(String action, [int version = 0]) async {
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
                rosterVersion: version,
              ),
              token,
            ),
          );
      if (!mounted) return;
      if (result.outgoing != 'active') {
        final repo = ref.read(identityProvider);
        await repo.queueNote(await repo.noteQueueKey(widget.id), null);
        if (!mounted) return;
      }
      if (result.outgoing == 'ended') {
        final repo = ref.read(identityProvider);
        try {
          final owner = await repo.diaryOwner();
          if (owner != null) await checkArchive(repo, owner);
        } catch (_) {
          if (mounted) setState(() => error = '解除已生效，请联网打开纪念日核对本机回忆');
        }
      }
      if (!mounted) return;
      if (action == 'preview' && result.outgoing != 'ended') {
        setState(() => busy = false);
        final choice = await showModalBottomSheet<String>(
          context: context,
          useSafeArea: true,
          builder: (c) => ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 28),
            children: [
              Text('与${widget.name}的伴侣关系', style: Leaf.title),
              const SizedBox(height: 12),
              Text(
                '我的共享${result.outgoing == 'active' ? '有效' : '已停止'} · 对方的共享${result.incoming == 'active' ? '有效' : '已停止'}',
                style: Leaf.caption,
              ),
              const SizedBox(height: 12),
              Surface(
                padding: 0,
                child: Column(
                  children: [
                    if (result.outgoing == 'active')
                      FamilyLink(
                        Icons.shield_outlined,
                        '停止我的共享',
                        () => Navigator.pop(c, 'stop'),
                        note: '保留伴侣关系和对方的共享',
                      ),
                    FamilyLink(
                      Icons.heart_broken_outlined,
                      '解除伴侣关系',
                      () => Navigator.pop(c, 'end'),
                      note: '双方仍留在「${widget.homeName}」',
                      tint: Leaf.blush,
                      tone: Leaf.clay,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              const Text('如需离开这个家，请在「家庭管理」中查看退出条件。', style: Leaf.caption),
            ],
          ),
        );
        if (!mounted || choice == null) return;
        if (choice == 'end') {
          final proceed = await Navigator.push<bool>(
            context,
            MaterialPageRoute(
              builder: (c) => Scaffold(
                appBar: AppBar(title: const Text('解除前请核对')),
                body: SafeArea(
                  child: ListView(
                    padding: const EdgeInsets.all(20),
                    children: [
                      Text('与${widget.name}解除伴侣关系', style: Leaf.title),
                      const SizedBox(height: 16),
                      ReviewLink(ref.read(identityProvider), family: widget.id),
                      const Facts([
                        (
                          Icons.shield_outlined,
                          '双方的伴侣共享立即停止',
                          '包括定位和相关 AI 使用。请另行核对长辈和其他独立授权。',
                        ),
                        (
                          Icons.groups_outlined,
                          '你们仍是家庭成员',
                          '小家和成员名单都保留，亲子关系和代管不变。',
                        ),
                        (
                          Icons.menu_book_outlined,
                          '各自保留原件和旧账',
                          '日记、健康和影像原件各自保留。共同相册和共同消费不再新增，历史按有效授权查看，已另存的副本无法收回。',
                        ),
                        (
                          Icons.event_outlined,
                          '分别处理未完成的待办',
                          '双方分别确认保留、转交或取消。纪念日转为个人回忆，往事默认不推荐，新伴侣不会继承旧记录。',
                        ),
                      ]),
                      const SizedBox(height: 20),
                      FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor: Leaf.clay,
                        ),
                        onPressed: () => Navigator.pop(c, true),
                        child: const Text('解除伴侣关系'),
                      ),
                      TextButton(
                        onPressed: () => Navigator.pop(c),
                        child: const Text('保留关系'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
          if (proceed != true || !mounted) return;
        }
        final end = choice == 'end';
        final ok = await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
            scrollable: true,
            title: Text(end ? '确认解除伴侣关系？' : '停止我的共享？'),
            content: Text(
              end
                  ? '无需对方同意，确认后立即生效，无法撤销。你和${widget.name}仍会留在「${widget.homeName}」。'
                  : '仅停止你向${widget.name}的伴侣共享、定位和相关 AI 使用。双方关系保留，已另存的内容无法收回。',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c),
                child: const Text('取消'),
              ),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: Leaf.clay),
                onPressed: () => Navigator.pop(c, true),
                child: Text(end ? '确认解除' : '确认停止'),
              ),
            ],
          ),
        );
        if (mounted && ok == true) await run(choice, result.rosterVersion);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              result.outgoing == 'ended' ? '已解除伴侣关系，双方仍在家中' : '已停止我的共享，伴侣关系保留',
            ),
          ),
        );
        await widget.refresh();
      }
    } catch (_) {
      if (mounted) {
        setState(() {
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
    return Column(
      children: [
        FamilyLink(
          Icons.favorite_outline,
          '伴侣关系',
          busy ? null : () => run('preview'),
          note: '共享状态与解除影响',
          tone: Leaf.clay,
          tint: Leaf.blush,
        ),
        if (busy) const LinearProgressIndicator(),
        if (error.isNotEmpty)
          Text(error, style: const TextStyle(color: Leaf.clay)),
      ],
    );
  }
}

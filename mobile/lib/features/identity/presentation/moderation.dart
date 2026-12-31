import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../data/identity_repository.dart';

class ModerationPage extends StatefulWidget {
  const ModerationPage(this.owner, this.repo, {super.key});
  final String owner;
  final IdentityRepository repo;
  @override
  State<ModerationPage> createState() => _ModerationState();
}

class _ModerationState extends State<ModerationPage>
    with WidgetsBindingObserver {
  final revision = IdentityRepository.sessionRevision.value;
  String item = '';
  ModerationView? view;
  bool busy = false;
  int request = 0;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(clear);
    load('查看');
  }

  void clear() {
    request++;
    setState(() {
      view = null;
      busy = false;
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) clear();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(clear);
    super.dispose();
  }

  Future<void> load(String action, {String? target}) async {
    if (busy || revision != IdentityRepository.sessionRevision.value) return;
    final id = ++request;
    final version = view?.version ?? 0;
    String reason = '';
    if (action != '查看') {
      final choices = switch (action) {
        '举报' || '投诉' => ['内容不实', '隐私侵权', '未成年人风险'],
        '屏蔽' || '取消屏蔽' => ['个人偏好'],
        '通过' || '解封' || '维持展示' => ['复核无违规'],
        '撤回' || '删除' || '申诉' => ['本人申请'],
        _ => ['违反社区规则', '隐私侵权', '未成年人风险'],
      };
      final choice = await showDialog<String>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text('$action · $item'),
          content: Text(switch (action) {
            '封禁' || '解封' => '对该作者在演练区的全部内容和互动资格生效，不影响家庭。',
            '删除' => '仅删除自己已撤回的这条内容，保留处置记录。',
            '通过' => '解除本条下架，封禁仍单独生效。',
            '撤回' || '下架' => '停止本条和平台副本的后续访问。家庭原件不变，不能远程收回已另存副本。',
            _ => '选择原因并确认。未成年人风险将优先停显。',
          }),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('取消'),
            ),
            for (final r in choices)
              TextButton(
                onPressed: () => Navigator.pop(c, r),
                child: Text('确认 · $r'),
              ),
          ],
        ),
      );
      if (choice == null || !mounted || id != request) return;
      reason = choice;
    }
    setState(() {
      busy = true;
      view = null;
      item = target ?? item;
    });
    ModerationView? result;
    try {
      result = await widget.repo.authenticatedOwner(
        widget.owner,
        (api, t) => api.moderateExperience(
          ModerationRequest(
            item: item,
            action: action,
            version: version,
            reason: reason,
          ),
          t,
        ),
      );
    } catch (_) {
      result = null;
    }
    if (!mounted || id != request) return;
    setState(() {
      busy = false;
      view = result;
      item = result?.key ?? item;
    });
  }

  @override
  Widget build(BuildContext context) {
    final v = view;
    return Scaffold(
      appBar: AppBar(title: const Text('公开经验治理')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('封闭演练 · 仅虚构样本\n审核与未成年人保护尚未验收，不开放发布。家庭原件不变，不能远程收回已另存副本。'),
            Wrap(
              spacing: 8,
              children: [
                if (v != null)
                  for (final entry in v.entries)
                    TextButton(
                      onPressed: () => load('查看', target: entry.key),
                      child: Text('${entry.kind} ${entry.key}'),
                    ),
                TextButton(
                  onPressed: busy ? null : () => load('查看'),
                  child: const Text('重新核对'),
                ),
              ],
            ),
            if (busy)
              const LinearProgressIndicator()
            else if (v == null)
              const Text('演练未开放或结果未确认，请联网重新核对。')
            else ...[
              Text(
                '$item · ${v.role} · ${v.status}',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 12),
              Text(v.content.isEmpty ? '当前不可访问' : v.content),
              const Text('屏蔽只影响本人。封禁限制该成员在演练区的展示与互动。撤回后才可删除本人内容。'),
              Wrap(
                spacing: 8,
                children: [
                  for (final a in v.actions.split(' '))
                    if (a.isNotEmpty)
                      OutlinedButton(onPressed: () => load(a), child: Text(a)),
                ],
              ),
              const Divider(),
              const Text('处理记录'),
              Text(v.history.isEmpty ? '暂无记录' : v.history),
            ],
          ],
        ),
      ),
    );
  }
}

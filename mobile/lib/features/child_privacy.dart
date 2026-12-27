import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../api/client.g.dart';
import 'identity/data/identity_repository.dart';

class PrivacyLink extends StatelessWidget {
  const PrivacyLink(this.repo, this.owner, {super.key});
  final IdentityRepository repo;
  final String owner;
  @override
  Widget build(BuildContext context) => ListTile(
    leading: const Icon(Icons.lock_outline),
    title: const Text('儿童隐私设置'),
    subtitle: const Text('查看已分享的内容，逐项申请撤回'),
    onTap: () => Navigator.push(
      context,
      MaterialPageRoute<void>(builder: (_) => _Page(repo, owner)),
    ),
  );
}

class _Page extends StatefulWidget {
  const _Page(this.repo, this.owner);
  final IdentityRepository repo;
  final String owner;
  @override
  State<_Page> createState() => _State();
}

class _State extends State<_Page> with WidgetsBindingObserver {
  final session = IdentityRepository.sessionRevision.value;
  PrivacyBoard? board;
  PrivacyGrant? retry;
  String message = '';
  int epoch = 0;
  bool foreground = true, busy = false;
  Timer? timer;
  PrivacyGrant? preview;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(clear);
    IdentityRepository.receiptScope.addListener(clear);
    load();
  }

  void clear() {
    timer?.cancel();
    epoch++;
    setState(() {
      board = null;
      preview = null;
      retry = null;
      busy = false;
      message = '请重新核对家庭与权限';
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    clear();
    if (foreground) load();
  }

  @override
  void dispose() {
    timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(clear);
    IdentityRepository.receiptScope.removeListener(clear);
    super.dispose();
  }

  Future<void> load([PrivacyGrant? grant, bool poll = false]) async {
    if (!foreground ||
        busy ||
        session != IdentityRepository.sessionRevision.value) {
      return;
    }
    timer?.cancel();
    final ticket = ++epoch;
    if (!poll) {
      setState(() {
        busy = true;
        message = '';
        board = null;
        preview = null;
        retry = null;
      });
    }
    try {
      final next = await widget.repo
          .authenticatedOwner(
            widget.owner,
            (api, t) => grant == null
                ? api.childPrivacy(t)
                : api.withdrawPrivacy(grant, t),
          )
          .timeout(const Duration(seconds: 8));
      if (!mounted || ticket != epoch) return;
      setState(() {
        board = next;
        busy = false;
        if (grant != null) message = '已撤回，原记录仍保留';
        if (!next.grants.any((g) => g.token == preview?.token)) preview = null;
      });
      timer = Timer(const Duration(seconds: 5), () => load(null, true));
    } catch (_) {
      if (!mounted || ticket != epoch) return;
      clear();
      retry = grant;
      message = '暂时无法核对，请刷新确认权限和撤回结果';
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('儿童隐私设置')),
    body: SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('外部 AI 和长期记忆默认关闭。儿童个人资料始终不会发送给模型。'),
          const Text('私人提问和未分享的日记只有本人可见。这里列出仍有效的日记作品、专注片段和年度回忆分享。撤回不改变代管关系。'),
          TextButton(
            onPressed: busy ? null : () => load(),
            child: const Text('重新核对'),
          ),
          if (busy) const LinearProgressIndicator(),
          if (message.isNotEmpty) Text(message),
          if (retry != null)
            TextButton(
              onPressed: () => load(retry),
              child: const Text('按原请求重试'),
            ),
          if (board?.grants.isEmpty == true) const Text('暂无有效分享'),
          for (final g in board?.grants ?? <PrivacyGrant>[])
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('${g.kind} · ${g.title.isEmpty ? "无标题" : g.title}'),
                    Text(
                      '${g.partner.link.home} · ${g.partner.asChild ? "分享给" : "来自"} ${g.partner.name}',
                    ),
                    Text(
                      '监护人 · ${g.partner.link.nickname} · ${g.partner.link.publicId}',
                    ),
                    if (preview?.token == g.token) ...[
                      Text(g.kind == '专注片段' ? '撤回后也会移出对应年度回忆。' : '双方将停止共享这一项。'),
                      TextButton(
                        onPressed: () => setState(() => preview = null),
                        child: const Text('取消'),
                      ),
                      FilledButton(
                        onPressed: () => load(g),
                        child: const Text('确认撤回'),
                      ),
                    ] else
                      TextButton(
                        onPressed: () => setState(() => preview = g),
                        child: const Text('申请撤回'),
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    ),
  );
}

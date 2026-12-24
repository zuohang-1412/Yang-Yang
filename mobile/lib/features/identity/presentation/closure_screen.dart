import 'package:yangyang/app/design.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../../../api/transport.dart';
import '../data/identity_repository.dart';

class ClosureScreen extends ConsumerStatefulWidget {
  const ClosureScreen({super.key});
  @override
  ConsumerState<ClosureScreen> createState() => _ClosureState();
}

class _ClosureState extends ConsumerState<ClosureScreen> {
  final initialRevision = IdentityRepository.sessionRevision.value;
  String report = '', password = '', message = '';
  Preview? preview;
  bool busy = false, confirm = false, done = false;
  Future<void> run(Future<void> Function(IdentityRepository) action) async {
    setState(() {
      busy = true;
      message = '';
    });
    try {
      await action(ref.read(identityProvider));
    } on ApiFailure catch (e) {
      if (e.code == 'code_expired' || e.code == 'sign_in_required') {
        preview = null;
        confirm = false;
        password = "";
      }
      message = switch (e.code) {
        'invalid_login' || 'invalid_input' => '请检查当前登录密码',
        'login_limited' => '尝试次数过多，请 5 分钟后再试。',
        'binding_required' => '请先绑定手机号',
        'review_required' => '影响已变化或代管未完成，请取消后重新核验',
        _ => '操作未核实，请返回检查登录状态并重新核验',
      };
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  Future<void> decide(bool submit) => run((repo) async {
    final receipt = await repo.decideClosure(
      Decision(ticket: preview!.ticket, confirmed: submit),
    );
    if (receipt.submitted) {
      done = true;
      preview = null;
      report = receipt.report;
      password = '';
    } else if (mounted) {
      Navigator.pop(context, false);
    }
  });
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
    valueListenable: IdentityRepository.sessionRevision,
    builder: (context, revision, _) {
      if (revision != initialRevision + (done ? 1 : 0)) {
        return PopScope(
          canPop: false,
          onPopInvokedWithResult: (popped, result) {
            if (!popped && !busy) Navigator.pop(context, true);
          },
          child: Scaffold(
            body: Center(
              child: busy
                  ? const CircularProgressIndicator()
                  : FilledButton(
                      onPressed: () => Navigator.pop(context, true),
                      child: const Text('会话已变化，未核实注销结果。返回登录'),
                    ),
            ),
          ),
        );
      }
      return _page();
    },
  );

  Widget _page() => PopScope(
    canPop: !busy && !done && preview == null,
    onPopInvokedWithResult: (popped, result) {
      if (!popped && !busy) {
        if (done) {
          Navigator.pop(context, true);
        } else if (preview != null) {
          decide(false);
        }
      }
    },
    child: Scaffold(
      appBar: AppBar(title: const Text('注销本人账号')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: AbsorbPointer(
          absorbing: busy,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 12,
            children: [
              if (done) ...[
                const Note(
                  Icons.task_alt_rounded,
                  '仅本次显示。所有在线会话已停用。离线设备联网后核验。',
                  title: '注销处理回执',
                  tone: Leaf.green,
                  tint: Leaf.mint,
                ),
                Text(report, style: const TextStyle(height: 1.6)),
                FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('返回登录'),
                ),
              ] else if (preview case final p?) ...[
                Text(p.impact, style: const TextStyle(height: 1.6)),
                const SizedBox(height: 16),
                const Text('含昵称、秧秧 ID、本人单人素材及获准导出的内容摘要。剪贴板可能被其他应用读取。'),
                OutlinedButton(
                  onPressed: () => run((_) async {
                    final archive = await ref
                        .read(identityProvider)
                        .authenticated(
                          (a, t) => a.closureExport(
                            ExportRequest(ticket: p.ticket),
                            t,
                          ),
                        );
                    await Clipboard.setData(ClipboardData(text: archive.data));
                    message = '已复制本人资料';
                  }),
                  child: const Text('导出本人资料到剪贴板'),
                ),
                if (!p.ready)
                  const Text('请取消申请后，前往「移交主要代管权」办理。')
                else if (!confirm)
                  FilledButton(
                    onPressed: () => setState(() {
                      confirm = true;
                      message = '';
                    }),
                    child: const Text('继续确认'),
                  )
                else ...[
                  const Note(
                    Icons.warning_amber_rounded,
                    '提交后立即停止账号访问，不能再登录。确认提交后，即使未收到回执，也会清除本账号的本机模型密钥。服务商处仍需另行吊销。确认申请注销本人账号？',
                    title: '请确认注销影响',
                    tone: Leaf.clay,
                    tint: Leaf.blush,
                  ),
                  FilledButton(
                    onPressed: () => decide(true),
                    child: const Text('确认提交注销申请'),
                  ),
                ],
                TextButton(
                  onPressed: () => decide(false),
                  child: const Text('取消申请'),
                ),
              ] else ...[
                const Note(
                  Icons.person_remove_outlined,
                  '请输入当前登录密码。核验结果五分钟内有效。',
                  title: '注销前先验证本人身份',
                  tone: Leaf.clay,
                  tint: Leaf.blush,
                ),
                TextField(
                  onChanged: (v) => password = v,
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: const InputDecoration(labelText: '当前密码'),
                ),
                FilledButton(
                  onPressed: () => run((repo) async {
                    preview = await repo.authenticated(
                      (a, t) => a.closurePreview(
                        PasswordProof(password: password),
                        t,
                      ),
                    );
                    password = '';
                  }),
                  child: const Text('核验并查看影响'),
                ),
              ],
              if (busy) const LinearProgressIndicator(),
              if (message.isNotEmpty) Text(message),
            ],
          ),
        ),
      ),
    ),
  );
}

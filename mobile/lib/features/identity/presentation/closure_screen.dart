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
  String phone = '', code = '', message = '';
  PhoneChallenge? challenge;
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
        challenge = null;
      }
      message = switch (e.code) {
        'wrong_code' => '验证码有误，请重新输入',
        'resend_later' => '请稍后重新获取',
        'binding_required' => '请使用本人已绑定的模拟号码',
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
    final receipt = await repo.authenticated(
      (a, t) => a.closureDecision(
        Decision(ticket: preview!.ticket, confirmed: submit),
        t,
      ),
    );
    if (receipt.submitted) {
      done = true;
      preview = null;
      await repo.restore();
    } else if (mounted) {
      Navigator.pop(context, false);
    }
  });
  @override
  Widget build(BuildContext context) => PopScope(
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
                  '已提交注销申请，所有设备已退出。资料尚未删除。',
                  title: '申请已提交',
                  tone: Leaf.green,
                  tint: Leaf.mint,
                ),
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
                    '提交后立即停止账号访问，不能再登录。确认申请注销本人账号？',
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
                  '仅限本机虚构身份。请用本人已绑定的模拟手机号核验。核验后五分钟内有效。',
                  title: '注销前先验证本人身份',
                  tone: Leaf.clay,
                  tint: Leaf.blush,
                ),
                TextField(
                  onChanged: (v) => phone = v.trim(),
                  decoration: const InputDecoration(labelText: '模拟手机号'),
                ),
                OutlinedButton(
                  onPressed: () => run((repo) async {
                    challenge = await repo.authenticated(
                      (a, t) => a.closureCode(PhoneRequest(phone: phone), t),
                    );
                  }),
                  child: const Text('获取注销验证码'),
                ),
                if (challenge case final sms?) ...[
                  Text('模拟注销码 ${sms.developmentCode}'),
                  TextField(
                    onChanged: (v) => code = v.trim(),
                    decoration: const InputDecoration(labelText: '验证码'),
                  ),
                  FilledButton(
                    onPressed: () => run((repo) async {
                      preview = await repo.authenticated(
                        (a, t) => a.closurePreview(
                          PhoneProof(challengeId: sms.challengeId, code: code),
                          t,
                        ),
                      );
                    }),
                    child: const Text('核验并查看影响'),
                  ),
                ],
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

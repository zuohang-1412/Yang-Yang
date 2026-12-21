import 'package:yangyang/app/design.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../../../api/transport.dart';
import '../data/identity_repository.dart';

class RecoveryScreen extends ConsumerStatefulWidget {
  const RecoveryScreen({super.key});
  @override
  ConsumerState<RecoveryScreen> createState() => _RecoveryState();
}

class _RecoveryState extends ConsumerState<RecoveryScreen> {
  final id = TextEditingController(),
      phone = TextEditingController(),
      proof = TextEditingController();
  final device = defaultTargetPlatform == TargetPlatform.iOS
      ? 'ios'
      : 'android';
  bool review = false, busy = false;
  PhoneChallenge? sms;
  String error = '';
  @override
  void dispose() {
    id.dispose();
    phone.dispose();
    proof.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    setState(() {
      busy = true;
      error = '';
    });
    final repo = ref.read(identityProvider);
    final uid = id.text.trim().toUpperCase();
    try {
      final challenge = sms;
      if (!review && challenge == null) {
        sms = await repo.sendCode(phone.text.trim());
        return;
      }
      final session = review
          ? await repo.recoverReview(
              ReviewRecovery(
                publicId: uid,
                device: device,
                confirmed: true,
                receipt: proof.text.trim(),
              ),
            )
          : await repo.recoverPhone(
              PhoneRecovery(
                publicId: uid,
                device: device,
                confirmed: true,
                challengeId: challenge!.challengeId,
                code: proof.text.trim(),
              ),
            );
      if (mounted) Navigator.pop(context, session);
    } on ApiFailure catch (e) {
      error = switch (e.code) {
        'phone_reassigned' => '号码已被重新分配，请改用本人复核。',
        'network' => '未收到结果，请检查连接并重新核对登录状态。',
        'resend_later' => '请稍后再获取验证码。',
        'code_expired' => '验证码失效，请重新获取。',
        _ => '核验未通过，请检查秧秧 ID 和凭证，或换一种方式。',
      };
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !busy,
    child: Scaffold(
      appBar: AppBar(title: const Text('找回本人账号')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          spacing: 12,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Note(
              Icons.phonelink_lock_rounded,
              '确认后其他设备将退出。原密钥需在本机重新配置，私密备份仍锁定。',
              title: device == 'ios' ? '恢复到这台 iOS 设备' : '恢复到这台 Android 设备',
              tint: Leaf.sky,
              tone: Leaf.lake,
            ),
            const Text(
              '家长可陪孩子申请复核，请交给孩子本人输入凭证。协助不开放私人日记。',
              style: Leaf.caption,
            ),
            TextField(
              controller: id,
              enabled: !busy,
              decoration: const InputDecoration(labelText: '本人秧秧 ID（YY 加十位数字）'),
            ),
            if (review)
              const Text('无法使用原号码或没有手机号？由模拟复核员独立核验本人后领取本机复核码，5 分钟内有效。')
            else
              TextField(
                controller: phone,
                enabled: !busy && sms == null,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(labelText: '原绑定测试手机号'),
              ),
            if (review || sms != null)
              TextField(
                controller: proof,
                enabled: !busy,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: review ? '24 位模拟复核码' : '六位验证码',
                ),
              ),
            if (!review && sms != null) ...[
              TextButton(
                onPressed: busy
                    ? null
                    : () => proof.text = sms!.developmentCode,
                child: const Text('填入模拟短信验证码'),
              ),
              TextButton(
                onPressed: busy
                    ? null
                    : () => setState(() {
                        sms = null;
                        proof.clear();
                        error = '';
                      }),
                child: const Text('重新获取'),
              ),
            ],
            if (error.isNotEmpty) Text(error),
            FilledButton(
              onPressed: busy ? null : submit,
              child: Text(!review && sms == null ? '获取模拟短信' : '确认恢复并退出其他设备'),
            ),
            TextButton(
              onPressed: busy
                  ? null
                  : () => setState(() {
                      review = !review;
                      proof.clear();
                      error = '';
                    }),
              child: Text(review ? '改用原手机号' : '改用本人复核'),
            ),
            TextButton(
              onPressed: busy ? null : () => Navigator.pop(context),
              child: const Text('取消找回'),
            ),
          ],
        ),
      ),
    ),
  );
}

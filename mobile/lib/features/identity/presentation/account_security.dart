part of 'account_screen.dart';

class _AccountSecurity extends StatelessWidget {
  const _AccountSecurity({required this.profile, required this.onSaved});
  final Profile profile;
  final ValueChanged<Profile> onSaved;
  @override
  Widget build(BuildContext context) {
    Future<void> change(bool phone) async {
      final result = await Navigator.push<Profile>(
        context,
        MaterialPageRoute(
          builder: (_) => _CredentialChange(profile: profile, phone: phone),
        ),
      );
      if (result != null && context.mounted) {
        onSaved(result);
        _toast(context, phone ? '已换绑，请用新号码登录' : '登录密码已修改');
      }
    }

    return Scaffold(
      appBar: AppBar(title: const Text('账号与安全')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          children: [
            const _Label('登录方式'),
            _Group(
              children: [
                _Setting(Icons.key_rounded, '修改密码', onTap: () => change(false)),
                _Setting(
                  Icons.phone_outlined,
                  '换绑手机号',
                  tone: Leaf.lake,
                  tint: Leaf.sky,
                  onTap: () => change(true),
                ),
              ],
            ),
            const SizedBox(height: 10),
            const Text(
              '修改前需要输入当前登录密码。确认变更后，本机保持登录，其他设备将退出。',
              style: Leaf.caption,
            ),
            const _Label('账号管理'),
            _Group(
              children: [
                _Setting(
                  Icons.person_remove_outlined,
                  '申请注销账号',
                  tone: Leaf.clay,
                  tint: Leaf.blush,
                  onTap: () async {
                    final closed = await Navigator.push<bool>(
                      context,
                      MaterialPageRoute(builder: (_) => const ClosureScreen()),
                    );
                    if (closed == true && context.mounted) {
                      Navigator.pop(context, true);
                    }
                  },
                ),
              ],
            ),
            const SizedBox(height: 10),
            const Text('可先核对影响、导出本人资料，在最后确认前取消申请。', style: Leaf.caption),
          ],
        ),
      ),
    );
  }
}

class _CredentialChange extends ConsumerStatefulWidget {
  const _CredentialChange({required this.profile, required this.phone});
  final Profile profile;
  final bool phone;
  @override
  ConsumerState<_CredentialChange> createState() => _CredentialChangeState();
}

class _CredentialChangeState extends ConsumerState<_CredentialChange> {
  final current = TextEditingController(),
      next = TextEditingController(),
      repeat = TextEditingController();
  final revision = IdentityRepository.sessionRevision.value;
  bool get phone => widget.phone;
  bool busy = false;
  String? error;
  int step = 0;
  @override
  void dispose() {
    for (final c in [current, next, repeat]) {
      c.dispose();
    }
    super.dispose();
  }

  void go(int target, {String? message}) {
    FocusScope.of(context).unfocus();
    setState(() {
      step = target;
      error = message;
    });
  }

  bool valid(String input) =>
      input.trim().runes.length >= 10 && input.runes.length <= 128;
  Future<void> submit() async {
    if (busy || revision != IdentityRepository.sessionRevision.value) return;
    if (step == 0) {
      if (!valid(current.text)) return go(0, message: '请输入 10 至 128 位的当前密码。');
      return go(1);
    }
    final value = phone ? next.text.trim() : next.text;
    if (step == 1) {
      if (phone) {
        if (!RegExp(r'^1[3-9][0-9]{9}$').hasMatch(value)) {
          return go(1, message: '请输入正确的 11 位手机号。');
        }
      } else {
        if (!valid(value)) return go(1, message: '新密码长度应为 10 至 128 位。');
        if (value == current.text) return go(1, message: '新密码不能与当前密码相同。');
        if (value != repeat.text) return go(1, message: '两次输入的新密码不一致。');
      }
      return go(2);
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final password = current.text;
      final result = await ref
          .read(identityProvider)
          .updateProfile(
            widget.profile.yangyangId,
            (api, t) => phone
                ? api.changePhone(
                    PhonePassword(phone: value, password: password),
                    t,
                  )
                : api.changePassword(
                    PasswordChange(password: password, newPassword: value),
                    t,
                  ),
          );
      if (mounted && revision == IdentityRepository.sessionRevision.value) {
        Navigator.pop(context, result);
      }
    } on ApiFailure catch (e) {
      if (!mounted) return;
      switch (e.code) {
        case 'verification_failed' || 'invalid_login' || 'login_limited':
          current.clear();
          go(
            0,
            message: e.code == 'login_limited'
                ? '尝试次数过多，请 5 分钟后再试。'
                : '当前密码有误，请重新输入。',
          );
        case 'phone_unavailable':
          go(1, message: '号码已绑定，请换一个号码。');
        case 'password_unchanged':
          go(1, message: '新密码不能与当前密码相同。');
        case 'binding_required':
          error = '请由监护人从原档案发起绑定。';
        case 'sign_in_required' || 'session_changed':
          error = '请重新登录。';
        case 'device_busy':
          error = '其他设备正在操作，请稍后重试。';
        default:
          error = '未能确认结果，请检查输入和连接后重试。';
      }
    } catch (_) {
      error = '暂时无法完成，请稍后重试。';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget password(String label, TextEditingController controller) => TextField(
    controller: controller,
    key: ValueKey(label),
    obscureText: true,
    autocorrect: false,
    enableSuggestions: false,
    keyboardType: TextInputType.visiblePassword,
    decoration: InputDecoration(
      labelText: label,
      prefixIcon: const Icon(Icons.lock_outline),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final labels = ['当前密码', phone ? '新手机号' : '设置密码', '确认变更'];
    return ValueListenableBuilder(
      valueListenable: IdentityRepository.sessionRevision,
      builder: (context, active, _) {
        if (active != revision) {
          return Scaffold(
            appBar: AppBar(),
            body: const Center(child: Text('账号已切换，请返回。')),
          );
        }
        return PopScope(
          canPop: !busy,
          child: Scaffold(
            appBar: AppBar(title: Text(phone ? '换绑手机号' : '修改密码')),
            body: SafeArea(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      spacing: 6,
                      children: [
                        for (final (i, label) in labels.indexed)
                          Expanded(
                            child: Column(
                              children: [
                                Container(
                                  height: 3,
                                  color: i <= step ? Leaf.green : Leaf.line,
                                ),
                                const SizedBox(height: 7),
                                Text(
                                  label,
                                  textAlign: TextAlign.center,
                                  style: Leaf.caption.copyWith(
                                    color: i <= step ? Leaf.green : Leaf.soft,
                                    fontWeight: i == step
                                        ? FontWeight.w600
                                        : null,
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 28),
                    if (step == 0) ...[
                      const Center(child: Mark(Icons.verified_user_outlined)),
                      const SizedBox(height: 12),
                      const Text(
                        '先确认是你本人',
                        style: Leaf.title,
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '当前账号 · ${widget.profile.nickname}',
                        textAlign: TextAlign.center,
                        style: Leaf.caption,
                      ),
                      const SizedBox(height: 20),
                      password('当前登录密码', current),
                      const SizedBox(height: 10),
                      const Text('最后确认变更时，服务端会核验当前密码。', style: Leaf.caption),
                    ] else if (step == 1 && phone) ...[
                      const Text('输入新的登录手机号', style: Leaf.title),
                      const SizedBox(height: 8),
                      const Text(
                        '手机号仅用作登录名。请仔细核对号码，换绑后密码保持不变。',
                        style: Leaf.caption,
                      ),
                      const SizedBox(height: 16),
                      TextField(
                        controller: next,
                        keyboardType: TextInputType.phone,
                        decoration: const InputDecoration(
                          labelText: '新手机号',
                          prefixIcon: Icon(Icons.phone_outlined),
                        ),
                      ),
                    ] else if (step == 1) ...[
                      const Text('设置新的登录密码', style: Leaf.title),
                      const SizedBox(height: 8),
                      const Text(
                        '长度为 10 至 128 位，请使用与当前密码不同的新密码。',
                        style: Leaf.caption,
                      ),
                      const SizedBox(height: 16),
                      password('新密码', next),
                      const SizedBox(height: 14),
                      password('确认新密码', repeat),
                    ] else ...[
                      Text(phone ? '核对新号码' : '核对登录信息', style: Leaf.title),
                      const SizedBox(height: 12),
                      Surface(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text('当前账号   ${widget.profile.nickname}'),
                            const Divider(),
                            Text(
                              phone
                                  ? '新手机号   ${next.text.trim()}'
                                  : '新密码   ••••••••••••',
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 15),
                      Text(
                        phone ? '以后用新号码和原密码登录。' : '以后用原登录名和新密码登录。',
                        style: Leaf.caption,
                      ),
                      const SizedBox(height: 12),
                      const Note(
                        Icons.info_outline,
                        '确认后，其他设备将退出登录。本机保持登录，档案和家庭关系不变。',
                        tone: Leaf.ochre,
                        tint: Leaf.cream,
                      ),
                    ],
                    if (error != null)
                      Semantics(
                        liveRegion: true,
                        child: Text(
                          error!,
                          style: const TextStyle(color: Leaf.clay),
                        ),
                      ),
                    const SizedBox(height: 20),
                    if (busy) const LinearProgressIndicator(),
                    FilledButton(
                      onPressed: busy ? null : submit,
                      child: Text(
                        step < 2
                            ? '下一步'
                            : phone
                            ? '确认换绑'
                            : '确认修改密码',
                      ),
                    ),
                    if (step > 0)
                      TextButton(
                        onPressed: busy ? null : () => go(step - 1),
                        child: const Text('上一步'),
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

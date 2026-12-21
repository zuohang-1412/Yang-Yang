import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../../../api/transport.dart';
import '../../../app/design.dart';
import '../../diary.dart';
import '../../startup/presentation/startup_screen.dart';
import 'home.dart';
import '../data/identity_repository.dart';
import 'closure_screen.dart';
import 'independent_screen.dart';
import 'primary_screen.dart';
import 'recovery_screen.dart';
import '../../children/presentation/binding_screen.dart';

class AccountScreen extends ConsumerStatefulWidget {
  const AccountScreen({super.key, this.showStartup = false});
  final bool showStartup;

  @override
  ConsumerState<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends ConsumerState<AccountScreen> {
  final _phone = TextEditingController();
  final _nickname = TextEditingController();
  final _code = TextEditingController();
  PhoneChallenge? _challenge;
  Profile? _profile;
  bool _created = false;
  bool _busy = false;
  bool _restoring = true;
  late bool _showStartup = widget.showStartup;
  bool _hasLocalDiary = false;
  String? _error;
  Timer? _timer;
  int _wait = 0;

  @override
  void initState() {
    super.initState();
    _restore();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _phone.dispose();
    _code.dispose();
    _nickname.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function(IdentityRepository) action) async {
    if (_busy) return;
    if (!_restoring) FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action(ref.read(identityProvider));
    } on ApiFailure catch (e) {
      _error = switch (e.code) {
        'phone_reassigned' => '号码已被重新分配，请换号或通过本人复核找回。',
        'network' => '暂时连不上服务，请检查连接后重试。',
        'resend_later' => '验证码刚刚发过，请稍后再试。',
        'code_expired' => '验证码已失效，请重新获取。',
        'wrong_code' => '验证码不对，请重新输入。',
        'nickname_required' => '首次注册，请填一个昵称。',
        'disabled' => '当前版本尚未开放注册。',
        'invalid_input' => '请检查号码、验证码和昵称。',
        _ => '暂时无法完成，请稍后重试。',
      };
    } on PlatformException {
      _error = '无法访问设备的安全存储，请解锁后重试。';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restore() => _run((repository) async {
    final local = await repository.diaryOwner();
    if (!mounted) return;
    if (local != null) setState(() => _hasLocalDiary = true);
    _profile = await repository.restore();
    _restoring = false;
  });

  void _send() {
    if (!RegExp(r'^1000000[0-9]{4}$').hasMatch(_phone.text)) {
      setState(() => _error = '请输入 11 位测试手机号');
      return;
    }
    _run((repository) async {
      final challenge = await repository.sendCode(_phone.text);
      if (!mounted) return;
      _code.clear();
      _challenge = challenge;
      _wait = challenge.retryAfter;
      final deadline = DateTime.now().add(Duration(seconds: _wait));
      _timer?.cancel();
      _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
        final remaining =
            (deadline.difference(DateTime.now()).inMilliseconds / 1000).ceil();
        setState(() => _wait = remaining.clamp(0, challenge.retryAfter));
        if (_wait == 0) timer.cancel();
      });
    });
  }

  void _verify() {
    if (_code.text.length != 6) {
      setState(() => _error = '请输入 6 位验证码');
      return;
    }
    _run((repository) async {
      final result = await repository.verify(
        _challenge!,
        _code.text,
        _nickname.text,
      );
      if (!mounted) return;
      _timer?.cancel();
      _profile = result.profile;
      _created = result.created;
      _challenge = null;
      _phone.clear();
      _code.clear();
      _nickname.clear();
    });
  }

  bool _personal = false;

  void _leaveAccount() {
    _profile = null;
    _created = false;
    _personal = false;
    _hasLocalDiary = false;
    _wait = 0;
    _error = null;
  }

  @override
  Widget build(BuildContext context) {
    final repo = ref.watch(identityProvider);
    // 核验与品牌动画并行，首屏结束时直接展示已取得的结果。
    if (_showStartup) {
      return StartupScreen(
        onFinished: () => setState(() => _showStartup = false),
      );
    }
    final profile = _profile;
    if (profile != null && !_personal) {
      return Home(
        key: ValueKey(profile.yangyangId),
        profile: profile,
        created: _created,
        repository: repo,
        openAccount: () => setState(() => _personal = true),
      );
    }
    return PopScope(
      canPop: !_personal && (!_busy || _restoring),
      onPopInvokedWithResult: (popped, _) {
        if (!popped && _personal && !_busy) setState(() => _personal = false);
      },
      child: Scaffold(
        appBar: profile == null
            ? null
            : AppBar(
                leading: BackButton(
                  onPressed: _busy
                      ? null
                      : () => setState(() => _personal = false),
                ),
                title: const Text('个人空间'),
              ),
        body: SafeArea(
          top: profile == null,
          child: SingleChildScrollView(
            key: ValueKey(profile?.yangyangId),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.fromLTRB(22, 8, 22, 28),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 470),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (profile == null) ...[
                      Row(
                        children: [
                          Image.asset(
                            'assets/sprout.png',
                            width: 38,
                            height: 38,
                            excludeFromSemantics: true,
                          ),
                          const SizedBox(width: 4),
                          const Expanded(
                            child: Text(
                              '秧秧',
                              style: TextStyle(
                                fontSize: 23,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 2,
                              ),
                            ),
                          ),
                          PopupMenuButton<String>(
                            tooltip: '更多',
                            icon: const Icon(Icons.more_horiz_rounded),
                            onSelected: (_) => context.push('/demo'),
                            itemBuilder: (_) => const [
                              PopupMenuItem(
                                value: 'demo',
                                child: Text('试用示例家庭'),
                              ),
                            ],
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      if (_challenge == null) ...[
                        ClipRRect(
                          borderRadius: BorderRadius.circular(24),
                          child: AspectRatio(
                            aspectRatio: 2.18,
                            child: Image.asset(
                              'assets/cottage.png',
                              fit: BoxFit.cover,
                              alignment: Alignment.centerRight,
                              excludeFromSemantics: true,
                            ),
                          ),
                        ),
                        const SizedBox(height: 28),
                      ],
                    ],
                    if (_restoring) ...[
                      _Title(_busy ? '正在恢复登录' : '暂时无法连接'),
                      const SizedBox(height: 18),
                      if (!_busy)
                        FilledButton(
                          onPressed: _restore,
                          child: const Text('重新连接'),
                        ),
                      if (_hasLocalDiary) ...[
                        const SizedBox(height: 12),
                        OutlinedButton.icon(
                          onPressed: () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => const Diary(),
                            ),
                          ),
                          icon: const Icon(Icons.lock_outline_rounded),
                          label: const Text('私人日记'),
                        ),
                        const SizedBox(height: 10),
                        const Text('已在这台设备登录过，可以离线查看本机记录。', style: _hint),
                      ],
                    ] else if (profile != null)
                      ..._signedIn(profile)
                    else
                      ..._form(),
                    if (_busy)
                      const Padding(
                        padding: EdgeInsets.only(top: 16),
                        child: LinearProgressIndicator(),
                      ),
                    if (_error case final error?)
                      Semantics(
                        liveRegion: true,
                        child: Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: Text(
                            error,
                            style: const TextStyle(color: Leaf.clay),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _open(Widget page) => _run((repo) async {
    final session = await Navigator.of(context)
        .push<SignIn>(MaterialPageRoute(builder: (_) => page));
    if (session == null || !mounted) return;
    final result = await repo.saveSession(session);
    if (!mounted) return;
    _timer?.cancel();
    _wait = 0;
    _challenge = null;
    _phone.clear();
    _code.clear();
    _nickname.clear();
    _profile = result.profile;
    _created = false;
  });

  List<Widget> _form() {
    final challenge = _challenge;
    return [
      _Title(challenge == null ? '手机号登录或注册' : '验证手机号'),
      const SizedBox(height: 8),
      if (challenge == null) const Text('首次验证后，你会获得专属秧秧 ID。', style: _hint),
      const SizedBox(height: 24),
      TextField(
        controller: _phone,
        onSubmitted: (_) => _send(),
        keyboardType: TextInputType.phone,
        enabled: !_busy && challenge == null,
        inputFormatters: [
          FilteringTextInputFormatter.digitsOnly,
          LengthLimitingTextInputFormatter(11),
        ],
        decoration: const InputDecoration(
          labelText: '手机号',
          prefixText: '+86  ',
          prefixIcon: Icon(Icons.phone_iphone_rounded),
        ),
      ),
      if (challenge == null) ...[
        const SizedBox(height: 12),
        const Text(
          '请用 1000000 开头的测试号码，如 10000000001。验证码在本机显示，不会发送短信。',
          style: _hint,
        ),
        const SizedBox(height: 26),
        FilledButton(
          onPressed: _busy ? null : _send,
          child: const Text('获取验证码'),
        ),
        const SizedBox(height: 10),
        Center(
          child: TextButton(
            onPressed: _busy ? null : () => _open(const RecoveryScreen()),
            child: const Text('找回本人账号'),
          ),
        ),
        const Divider(),
        OutlinedButton.icon(
          onPressed: _busy
              ? null
              : () => _open(const BindingScreen(child: true)),
          icon: const Icon(Icons.face_outlined),
          label: const Text('孩子开通或用秧秧 ID 登录'),
        ),
      ] else ...[
        Wrap(
          alignment: WrapAlignment.end,
          children: [
            TextButton(
              onPressed: _busy
                  ? null
                  : () => setState(() {
                      _timer?.cancel();
                      _challenge = null;
                      _error = null;
                      _code.clear();
                      _nickname.clear();
                    }),
              child: const Text('更换号码'),
            ),
            TextButton(
              onPressed: _busy || _wait > 0 ? null : _send,
              child: Text(_wait > 0 ? '$_wait 秒后重发' : '重新获取'),
            ),
          ],
        ),
        TextField(
          controller: _code,
          enabled: !_busy,
          keyboardType: TextInputType.number,
          inputFormatters: [
            FilteringTextInputFormatter.digitsOnly,
            LengthLimitingTextInputFormatter(6),
          ],
          decoration: const InputDecoration(labelText: '6 位验证码'),
        ),
        TextButton(
          onPressed: _busy
              ? null
              : () => _code.text = challenge.developmentCode,
          child: Text('填入模拟验证码 ${challenge.developmentCode}'),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _nickname,
          onSubmitted: (_) => _verify(),
          enabled: !_busy,
          maxLength: 24,
          decoration: const InputDecoration(
            labelText: '昵称',
            hintText: '仅首次注册时填写',
          ),
        ),
        const Text('登录已有账号时，昵称保持不变。', style: _hint),
        const SizedBox(height: 24),
        FilledButton(
          onPressed: _busy ? null : _verify,
          child: const Text('验证并进入'),
        ),
      ],
    ];
  }

  List<Widget> _signedIn(Profile profile) => [
    Landscape(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _Title(profile.nickname),
          const SizedBox(height: 12),
          const Text('我的秧秧 ID', style: _hint),
          SelectableText(profile.yangyangId, style: Leaf.title),
        ],
      ),
    ),
    const SizedBox(height: 12),
    const Text('把秧秧 ID 告诉家人，他们就可以向你发出邀请。', style: _hint),
    const SizedBox(height: 14),
    FilledButton.icon(
      icon: const Icon(Icons.edit_outlined),
      onPressed: () =>
          Navigator.of(context)
              .push(MaterialPageRoute<void>(builder: (_) => const Diary())),
      label: const Text('写私人日记'),
    ),
    const Section('登录与资料'),
    ProfileEditor(
      key: ValueKey('edit-${profile.yangyangId}'),
      onSaved: (updated) => setState(() => _profile = updated),
    ),
    const SizedBox(height: 8),
    ChildPhoneForm(key: ValueKey(profile.yangyangId)),
    const Section('档案管理'),
    Surface(
      padding: 2,
      child: Column(
        children: [
          ListTile(
            leading: const Icon(Icons.supervisor_account_outlined),
            trailing: const Icon(Icons.chevron_right_rounded),
            title: const Text('移交主要代管权'),
            onTap: _busy
                ? null
                : () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const PrimaryScreen(),
                    ),
                  ),
          ),
          ListTile(
            leading: const Icon(Icons.verified_user_outlined),
            trailing: const Icon(Icons.chevron_right_rounded),
            title: const Text('独立管理档案'),
            onTap: _busy
                ? null
                : () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const IndependentScreen(),
                    ),
                  ),
          ),
        ],
      ),
    ),
    const SizedBox(height: 24),
    OutlinedButton.icon(
      icon: const Icon(Icons.logout_rounded),
      onPressed: _busy
          ? null
          : () => _run((repository) async {
              await repository.signOut();
              _leaveAccount();
            }),
      label: const Text('退出此设备'),
    ),
    const SizedBox(height: 12),
    TextButton(
      style: TextButton.styleFrom(foregroundColor: Leaf.clay),
      onPressed: _busy
          ? null
          : () async {
              final submitted = await Navigator.of(context).push<bool>(
                MaterialPageRoute(builder: (_) => const ClosureScreen()),
              );
              if (submitted == true && mounted) setState(_leaveAccount);
            },
      child: const Text('申请注销'),
    ),
  ];
}

const _hint = Leaf.caption;

class _Title extends StatelessWidget {
  const _Title(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Semantics(
    header: true,
    child: Text(
      text,
      style: const TextStyle(
        fontSize: 27,
        fontWeight: FontWeight.w700,
        height: 1.35,
      ),
    ),
  );
}

class ChildPhoneForm extends ConsumerStatefulWidget {
  const ChildPhoneForm({super.key});
  @override
  ConsumerState<ChildPhoneForm> createState() => _ChildPhoneFormState();
}

class _ChildPhoneFormState extends ConsumerState<ChildPhoneForm> {
  final phone = TextEditingController(),
      password = TextEditingController(),
      code = TextEditingController();
  PhoneChallenge? sms;
  bool busy = false, done = false;
  String message = '';
  @override
  void dispose() {
    phone.dispose();
    password.dispose();
    code.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    final challenge = sms;
    setState(() {
      busy = true;
      message = '';
    });
    try {
      final repo = ref.read(identityProvider);
      if (challenge == null) {
        sms = await repo.sendCode(phone.text);
      } else {
        final body = AddChildPhone(
          challengeId: challenge.challengeId,
          code: code.text,
          password: password.text,
        );
        await repo.authenticated(
          (api, token) => api.addChildPhone(body, token),
        );
        if (!mounted) return;
        password.clear();
        code.clear();
        phone.clear();
        sms = null;
        done = true;
      }
    } on ApiFailure catch (e) {
      message = switch (e.code) {
        'phone_reassigned' => '号码已被重新分配，请换号或通过本人复核找回。',
        'phone_review' => '号码已有账号，请先核对原账号。未覆盖任何资料，可换号重试。',
        'phone_unavailable' => '仅限尚未绑定手机的儿童本人账号，不能换绑。',
        'invalid_login' => '请核对原账号密码。',
        'wrong_code' => '验证码不正确，请重新输入。',
        'code_expired' => '验证码失效，请重新获取。',
        'resend_later' => '请稍后再获取验证码。',
        'invalid_input' => '请检查测试号码、六位验证码和至少十位的原密码。',
        _ => '暂时无法确认，请检查登录和网络。',
      };
    } on PlatformException {
      message = '请解锁设备后重试。';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (done) return const Text('已补绑，可用手机号或原秧秧 ID 登录。家长协助范围不变。');
    return ExpansionTile(
      leading: const Icon(Icons.phone_iphone_rounded),
      title: const Text('儿童账号补绑手机号'),
      children: [
        const Note(Icons.lock_outline, '仅供孩子本人操作。只增加登录方式，原记录和家长协助不变。'),
        TextField(
          controller: phone,
          enabled: !busy && sms == null,
          keyboardType: TextInputType.phone,
          decoration: const InputDecoration(labelText: '测试手机号（1000000 加四位数字）'),
        ),
        if (sms case final challenge?) ...[
          TextField(
            controller: code,
            enabled: !busy,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: '六位验证码'),
          ),
          TextButton(
            onPressed: busy
                ? null
                : () => code.text = challenge.developmentCode,
            child: const Text('填入模拟短信验证码'),
          ),
          TextField(
            controller: password,
            enabled: !busy,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            decoration: const InputDecoration(labelText: '原秧秧账号密码'),
          ),
          TextButton(
            onPressed: busy
                ? null
                : () => setState(() {
                    sms = null;
                    code.clear();
                    password.clear();
                    message = '';
                  }),
            child: const Text('换号码或重新获取'),
          ),
        ],
        if (message.isNotEmpty) Text(message),
        const SizedBox(height: 12),
        FilledButton(
          onPressed: busy ? null : submit,
          child: Text(sms == null ? '获取模拟短信' : '验证并补绑'),
        ),
      ],
    );
  }
}

class ProfileEditor extends ConsumerStatefulWidget {
  const ProfileEditor({super.key, required this.onSaved});
  final ValueChanged<Profile> onSaved;
  @override
  ConsumerState<ProfileEditor> createState() => _ProfileEditorState();
}

class _ProfileEditorState extends ConsumerState<ProfileEditor> {
  final name = TextEditingController(),
      phone = TextEditingController(),
      code = TextEditingController();
  PhoneChallenge? challenge;
  bool busy = false;
  String message = '';
  @override
  void dispose() {
    name.dispose();
    phone.dispose();
    code.dispose();
    super.dispose();
  }

  Future<void> run(Future<String> Function(IdentityRepository) action) async {
    if (busy) return;
    FocusScope.of(context).unfocus();
    setState(() {
      busy = true;
      message = '';
    });
    try {
      message = await action(ref.read(identityProvider));
    } on ApiFailure catch (e) {
      message = switch (e.code) {
        'phone_reassigned' => '号码已被重新分配，请换号或通过本人复核找回。',
        'phone_unavailable' => '号码已绑定，请换一个号码。',
        'binding_required' => '请先在下方绑定手机号。',
        'wrong_code' => '验证码不对，请重试。',
        'code_expired' => '验证码已失效，请重新获取。',
        'resend_later' => '请等待一分钟再发送。',
        'sign_in_required' => '请重新登录。',
        _ => '未能确认结果，请检查输入和连接后重试。',
      };
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => ExpansionTile(
    leading: const Icon(Icons.badge_outlined),
    title: const Text('本人资料与换绑'),
    children: [
      TextField(
        controller: name,
        enabled: !busy,
        maxLength: 24,
        decoration: const InputDecoration(labelText: '新昵称'),
      ),
      TextButton(
        onPressed: busy
            ? null
            : () => run((repo) async {
                if (name.text.trim().isEmpty) return '请输入昵称';
                final result = await repo.authenticated(
                  (api, t) =>
                      api.renameSelf(Nickname(nickname: name.text.trim()), t),
                );
                if (mounted) {
                  widget.onSaved(result);
                  name.clear();
                }
                return '昵称已更新';
              }),
        child: const Text('保存昵称'),
      ),
      const Divider(),
      const Note(
        Icons.info_outline_rounded,
        '仅限模拟号码。换绑后旧号不能登录或找回本账号，其他设备将退出。档案、秧秧 ID 和家庭关系不变。',
        tone: Leaf.ochre,
        tint: Leaf.cream,
      ),
      TextField(
        controller: phone,
        enabled: !busy,
        keyboardType: TextInputType.phone,
        onChanged: (_) => setState(() {
          challenge = null;
          code.clear();
          message = '';
        }),
        decoration: const InputDecoration(labelText: '新手机号（1000000 开头）'),
      ),
      TextButton(
        onPressed: busy
            ? null
            : () => run((repo) async {
                if (!RegExp(r'^1000000[0-9]{4}$').hasMatch(phone.text)) {
                  return '请输入 11 位模拟号码';
                }
                code.clear();
                challenge = await repo.authenticated(
                  (api, t) =>
                      api.changeCode(PhoneRequest(phone: phone.text), t),
                );
                return '';
              }),
        child: const Text('获取换绑验证码'),
      ),
      if (challenge case final proof?) ...[
        Text('模拟换绑码 ${proof.developmentCode}'),
        TextField(
          controller: code,
          enabled: !busy,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(labelText: '换绑验证码'),
        ),
        FilledButton(
          onPressed: busy
              ? null
              : () => run((repo) async {
                  final result = await repo.authenticated(
                    (api, t) => api.changePhone(
                      PhoneProof(
                        challengeId: proof.challengeId,
                        code: code.text,
                      ),
                      t,
                    ),
                  );
                  if (mounted) {
                    widget.onSaved(result);
                    challenge = null;
                    phone.clear();
                    code.clear();
                  }
                  return '已换绑，今后请用新号登录';
                }),
          child: const Text('确认换绑'),
        ),
      ],
      if (message.isNotEmpty) Text(message),
    ],
  );
}

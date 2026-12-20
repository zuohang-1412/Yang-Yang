import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../../../api/transport.dart';
import '../../assistant.dart';
import '../data/identity_repository.dart';
import 'closure_screen.dart';
import 'independent_screen.dart';
import 'primary_screen.dart';
import 'recovery_screen.dart';
import '../../children/presentation/binding_screen.dart';

class AccountScreen extends ConsumerStatefulWidget {
  const AccountScreen({super.key});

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

  @override
  Widget build(BuildContext context) {
    // 当前页面独占客户端，退出后销毁，避免跨账号复用页面状态。
    ref.watch(identityProvider);
    return PopScope(
      canPop: !_busy || _restoring,
      child: Scaffold(
        appBar: AppBar(
          systemOverlayStyle: SystemUiOverlayStyle.dark,
          backgroundColor: Colors.transparent,
          scrolledUnderElevation: 0,
        ),
        body: SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(26, 12, 26, 28),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 430),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Image.asset(
                        'assets/sprout.png',
                        width: 54,
                        excludeFromSemantics: true,
                      ),
                    ),
                    const SizedBox(height: 22),
                    if (_restoring) ...[
                      if (!_busy)
                        FilledButton(
                          onPressed: _restore,
                          child: const Text('重新连接'),
                        ),
                    ] else if (_profile case final profile?)
                      ..._signedIn(profile)
                    else
                      ..._form(),
                    if (_busy)
                      const Padding(
                        padding: EdgeInsets.all(16),
                        child: Center(child: CircularProgressIndicator()),
                      ),
                    if (_error case final error?)
                      Semantics(
                        liveRegion: true,
                        child: Padding(
                          padding: const EdgeInsets.only(top: 16),
                          child: Text(
                            error,
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.error,
                            ),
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
      TextButton(
        onPressed: _busy ? null : () => _open(const RecoveryScreen()),
        child: const Text('找回本人账号'),
      ),
      OutlinedButton(
        onPressed: _busy ? null : () => _open(const BindingScreen(child: true)),
        child: const Text('孩子开通或用秧秧 ID 登录'),
      ),
      const _Title('手机号登录或注册'),
      const SizedBox(height: 10),
      const Text('首次验证后领取你的秧秧 ID。已有账号会沿用原来的档案。', style: _hint),
      const SizedBox(height: 28),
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
        ),
      ),
      if (challenge == null) ...[
        const SizedBox(height: 12),
        const Text(
          '本地模拟短信 · 请用 1000000 开头的 11 位号码，例如 10000000001。不会发送真实短信。',
          style: _hint,
        ),
        const SizedBox(height: 26),
        FilledButton(
          onPressed: _busy ? null : _send,
          child: const Text('获取验证码'),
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
    _Title(_created ? '你好，${profile.nickname}' : '欢迎回来，${profile.nickname}'),
    const SizedBox(height: 24),
    DecoratedBox(
      decoration: BoxDecoration(
        color: const Color(0xFFE4EEDC),
        borderRadius: BorderRadius.circular(22),
      ),
      child: Padding(
        padding: const EdgeInsets.all(22),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('我的秧秧 ID', style: _hint),
            const SizedBox(height: 8),
            SelectableText(
              profile.yangyangId,
              style: const TextStyle(
                fontSize: 25,
                fontWeight: FontWeight.w700,
                letterSpacing: 1.2,
              ),
            ),
          ],
        ),
      ),
    ),
    const SizedBox(height: 18),
    const Text('家人可以用这个 ID 找到你。你也可以先为孩子建家，以后再邀请家人。', style: _hint),
    const SizedBox(height: 32),
    const AssistantButton(),
    ProfileEditor(
      key: ValueKey('edit-${profile.yangyangId}'),
      onSaved: (updated) => setState(() => _profile = updated),
    ),
    OutlinedButton(
      onPressed: _busy
          ? null
          : () async {
              final submitted = await Navigator.of(context).push<bool>(
                MaterialPageRoute(builder: (_) => const ClosureScreen()),
              );
              if (submitted == true && mounted) {
                setState(() {
                  _profile = null;
                  _created = false;
                });
              }
            },
      child: const Text('申请注销'),
    ),
    ChildPhoneForm(key: ValueKey(profile.yangyangId)),
    OutlinedButton(
      onPressed: _busy
          ? null
          : () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const PrimaryScreen()),
            ),
      child: const Text('移交主要代管权'),
    ),
    OutlinedButton(
      onPressed: _busy
          ? null
          : () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const IndependentScreen(),
              ),
            ),
      child: const Text('独立管理档案'),
    ),
    FilledButton(
      onPressed: _busy ? null : () => context.push('/invitations'),
      child: const Text('小家与邀请'),
    ),
    const SizedBox(height: 12),
    OutlinedButton(
      onPressed: _busy ? null : () => context.push('/parents'),
      child: const Text('家长与孩子'),
    ),
    const SizedBox(height: 12),
    OutlinedButton(
      onPressed: _busy ? null : () => context.push('/children'),
      child: const Text('孩子的档案'),
    ),
    const SizedBox(height: 12),
    OutlinedButton(
      onPressed: _busy ? null : () => context.push('/care'),
      child: const Text('照护权限'),
    ),
    const SizedBox(height: 12),
    OutlinedButton(
      onPressed: _busy
          ? null
          : () => _run((repository) async {
              await repository.signOut();
              _profile = null;
              _created = false;
            }),
      child: const Text('退出此设备'),
    ),
  ];
}

const _hint = TextStyle(fontSize: 15, height: 1.65, color: Color(0xFF536955));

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
      title: const Text('儿童账号补绑手机号'),
      children: [
        const Text('仅供孩子本人操作。只增加登录方式，原记录和家长协助不变。'),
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
      const Text('仅限模拟号码。换绑后旧号不能登录或找回本账号，其他设备将退出。档案、秧秧 ID 和家庭关系不变。'),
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

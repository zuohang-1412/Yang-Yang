import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../../../api/transport.dart';
import '../../../app/design.dart';
import '../../diary.dart';
import '../../reminders.dart' show ReminderBell;
import '../../startup/presentation/startup_screen.dart';
import 'home.dart';
import '../data/identity_repository.dart';
import 'closure_screen.dart';
import 'independent_screen.dart';
import 'primary_screen.dart';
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
  final _password = TextEditingController();
  final _repeat = TextEditingController();
  bool _register = false;
  bool _visible = false;
  Profile? _profile;
  bool _created = false;
  bool _busy = false;
  bool _restoring = true;
  late bool _showStartup = widget.showStartup;
  String? _localOwner;
  String? _error;

  @override
  void initState() {
    super.initState();
    _restore();
  }

  @override
  void dispose() {
    _phone.dispose();
    _password.dispose();
    _repeat.dispose();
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
        'invalid_login' => '手机号或密码不正确',
        'login_limited' => '尝试次数过多，请 5 分钟后再试。',
        'phone_unavailable' => '该手机号无法注册。已有账号请返回登录。',
        'network' => '暂时连不上服务，请检查连接后重试。',
        'nickname_required' => '请填写昵称',
        'disabled' => '当前版本未配置登录服务。',
        'invalid_input' => '请检查手机号、密码和昵称。',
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
    setState(() => _localOwner = local);
    _profile = await repository.restore();
    _restoring = false;
  });

  void _resetForm() {
    _visible = false;
    _password.clear();
    _repeat.clear();
    _nickname.clear();
    _error = null;
  }

  void _submit() {
    if (_busy) return;
    final phone = _phone.text;
    final password = _password.text;
    String? problem;
    if (!RegExp(r'^1[3-9][0-9]{9}$').hasMatch(phone)) {
      problem = '请输入正确的 11 位手机号';
    } else if (password.isEmpty) {
      problem = '请输入密码';
    } else if (password.trim().runes.length < 10 ||
        password.runes.length > 128) {
      problem = '密码长度应为 10 至 128 位';
    } else if (_register && password != _repeat.text) {
      problem = '两次输入的密码不一致';
    } else if (_register && _nickname.text.trim().isEmpty) {
      problem = '请填写昵称';
    }
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    _run((repository) async {
      final result = _register
          ? await repository.register(phone, password, _nickname.text)
          : await repository.login(phone, password);
      if (!mounted) return;
      TextInput.finishAutofillContext();
      _profile = result.profile;
      _created = result.created;
      _register = false;
      _phone.clear();
      _resetForm();
    });
  }

  bool _personal = false;

  void _leaveAccount() {
    _profile = null;
    _created = false;
    _personal = false;
    _localOwner = null;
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
                        ],
                      ),
                      const SizedBox(height: 16),
                      if (!_register) ...[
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
                      if (_localOwner case final owner?) ...[
                        if (!_busy)
                          ReminderBell(owner, repo, key: ValueKey(owner)),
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
                    if (_restoring || profile != null) ..._status(),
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
    _phone.clear();
    _resetForm();
    _profile = result.profile;
    _created = false;
  });

  List<Widget> _status() => [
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
          child: Text(error, style: const TextStyle(color: Leaf.clay)),
        ),
      ),
  ];

  List<Widget> _form() => [
    _Title(_register ? '注册新账号' : '手机号登录'),
    const SizedBox(height: 8),
    Text(
      _register ? '手机号仅用作登录名，请核对号码并牢记密码。暂不支持找回密码。' : '用手机号和密码进入你的个人空间。',
      style: _hint,
    ),
    const SizedBox(height: 20),
    AutofillGroup(
      onDisposeAction: AutofillContextAction.cancel,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 14,
        children: [
          TextField(
            controller: _phone,
            keyboardType: TextInputType.phone,
            autofillHints: const [AutofillHints.username],
            textInputAction: TextInputAction.next,
            enabled: !_busy,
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
          TextField(
            controller: _password,
            obscureText: !_visible,
            autocorrect: false,
            enableSuggestions: false,
            keyboardType: TextInputType.visiblePassword,
            textInputAction: _register
                ? TextInputAction.next
                : TextInputAction.done,
            autofillHints: [
              _register ? AutofillHints.newPassword : AutofillHints.password,
            ],
            enabled: !_busy,
            onSubmitted: _register ? null : (_) => _submit(),
            decoration: InputDecoration(
              labelText: _register ? '设置密码（10 至 128 位）' : '密码',
              prefixIcon: const Icon(Icons.lock_outline_rounded),
              suffixIcon: IconButton(
                tooltip: _visible ? '隐藏密码' : '显示密码',
                onPressed: _busy
                    ? null
                    : () => setState(() => _visible = !_visible),
                icon: Icon(
                  _visible
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                ),
              ),
            ),
          ),
          if (_register) ...[
            TextField(
              controller: _repeat,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              keyboardType: TextInputType.visiblePassword,
              autofillHints: const [AutofillHints.newPassword],
              textInputAction: TextInputAction.next,
              enabled: !_busy,
              decoration: const InputDecoration(
                labelText: '确认密码',
                prefixIcon: Icon(Icons.lock_outline_rounded),
              ),
            ),
            TextField(
              controller: _nickname,
              enabled: !_busy,
              onSubmitted: (_) => _submit(),
              maxLength: 24,
              decoration: const InputDecoration(
                labelText: '昵称',
                prefixIcon: Icon(Icons.person_outline_rounded),
              ),
            ),
          ],
        ],
      ),
    ),
    ..._status(),
    const SizedBox(height: 20),
    FilledButton(
      onPressed: _busy ? null : _submit,
      child: Text(_register ? '注册并登录' : '登录'),
    ),
    TextButton(
      onPressed: _busy
          ? null
          : () {
              FocusScope.of(context).unfocus();
              TextInput.finishAutofillContext(shouldSave: false);
              setState(() {
                _register = !_register;
                _resetForm();
              });
            },
      child: Text(_register ? '返回登录' : '注册新账号'),
    ),
    if (!_register) ...[
      const Divider(),
      OutlinedButton.icon(
        onPressed: _busy
            ? null
            : () {
                _resetForm();
                _open(const BindingScreen(child: true));
              },
        icon: const Icon(Icons.face_outlined),
        label: const Text('孩子开通或用秧秧 ID 登录'),
      ),
    ],
  ];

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
  final phone = TextEditingController(), password = TextEditingController();
  bool busy = false, done = false;
  String message = '';
  @override
  void dispose() {
    phone.dispose();
    password.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    setState(() {
      busy = true;
      message = '';
    });
    try {
      final repo = ref.read(identityProvider);
      final body = PhonePassword(
        phone: phone.text.trim(),
        password: password.text,
      );
      await repo.authenticated((api, token) => api.addChildPhone(body, token));
      if (!mounted) return;
      password.clear();
      phone.clear();
      done = true;
    } on ApiFailure catch (e) {
      message = switch (e.code) {
        'login_limited' => '尝试次数过多，请 5 分钟后再试。',
        'phone_review' => '号码已有账号，请先核对原账号。未覆盖任何资料，可换号重试。',
        'phone_unavailable' => '仅限尚未绑定手机的儿童本人账号，不能换绑。',
        'invalid_login' => '请核对原账号密码。',
        'invalid_input' => '请检查手机号和原账号密码。',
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
          enabled: !busy,
          keyboardType: TextInputType.phone,
          onChanged: (_) => setState(() {
            password.clear();
            message = '';
          }),
          decoration: const InputDecoration(labelText: '手机号'),
        ),
        TextField(
          controller: password,
          enabled: !busy,
          obscureText: true,
          autocorrect: false,
          enableSuggestions: false,
          decoration: const InputDecoration(labelText: '原秧秧账号密码'),
        ),
        if (message.isNotEmpty) Text(message),
        const SizedBox(height: 12),
        FilledButton(
          onPressed: busy ? null : submit,
          child: const Text('验证并补绑'),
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
      password = TextEditingController();
  bool busy = false;
  String message = '';
  @override
  void dispose() {
    name.dispose();
    password.dispose();
    phone.dispose();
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
        'login_limited' => '尝试次数过多，请 5 分钟后再试。',
        'phone_unavailable' => '号码已绑定，请换一个号码。',
        'binding_required' => '请先在下方绑定手机号。',
        'invalid_login' => '当前密码有误。',
        'invalid_input' => '请检查新手机号和当前密码。',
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
        '新手机号将用作登录名，密码不变。换绑后其他设备将退出，档案和家庭关系不变。',
        tone: Leaf.ochre,
        tint: Leaf.cream,
      ),
      TextField(
        controller: phone,
        enabled: !busy,
        keyboardType: TextInputType.phone,
        onChanged: (_) => setState(() {
          password.clear();
          message = '';
        }),
        decoration: const InputDecoration(labelText: '新手机号'),
      ),
      TextField(
        controller: password,
        enabled: !busy,
        obscureText: true,
        autocorrect: false,
        enableSuggestions: false,
        decoration: const InputDecoration(labelText: '当前密码'),
      ),
      FilledButton(
        onPressed: busy
            ? null
            : () => run((repo) async {
                final result = await repo.authenticated(
                  (api, t) => api.changePhone(
                    PhonePassword(
                      phone: phone.text.trim(),
                      password: password.text,
                    ),
                    t,
                  ),
                );
                if (mounted) {
                  widget.onSaved(result);
                  phone.clear();
                  password.clear();
                }
                return '已换绑，今后请用新号登录';
              }),
        child: const Text('确认换绑'),
      ),
      if (message.isNotEmpty) Text(message),
    ],
  );
}

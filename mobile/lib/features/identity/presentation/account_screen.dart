import 'groups.dart';
import "experience.dart";
import 'sharing_page.dart';
import 'follow_up_page.dart';
import 'community.dart';
import 'moderation.dart';
import '../../playlist.dart';

import 'dart:convert';

import '../../assistant.dart' show AssistantButton;
import '../../daily_plan.dart';
import '../../child_home.dart';
import '../../personal_tools.dart';
import '../../service_exit.dart';
import '../../care/presentation/care_screen.dart';
import '../../family/presentation/content_screen.dart';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../../../api/transport.dart';
import '../../../app/design.dart';
import '../../../app/privacy.dart';
import '../../diary.dart';
import '../../diary_store.dart' show serverRecordsEnabled;
import '../../timeline.dart';
import '../../family_gift.dart';
import '../../legacy.dart';
import '../../take_story.dart';
import '../../reminders.dart' show ReminderBell;
import '../../startup/presentation/startup_screen.dart';
import 'home.dart';
import '../data/identity_repository.dart';
import 'closure_screen.dart';
import 'devices.dart';
import 'independent_screen.dart';
import 'primary_screen.dart';
import 'profile_avatar.dart';
import '../data/local_profile.dart';
part 'personal_space.dart';
part 'profile_editor.dart';
part 'account_security.dart';

class AccountScreen extends ConsumerStatefulWidget {
  const AccountScreen({super.key, this.showStartup = false});
  final bool showStartup;

  @override
  ConsumerState<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends ConsumerState<AccountScreen>
    with WidgetsBindingObserver {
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
    WidgetsBinding.instance.addObserver(this);
    _restore();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _restoring && !_busy) {
      _restore();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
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
        'binding_required' => '请由监护人从原档案发起绑定。',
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

  Widget _space(Profile profile, IdentityRepository repo) => _PersonalSpace(
    repo: repo,
    profile: profile,
    busy: _busy,
    onSaved: (updated) {
      if (mounted) setState(() => _profile = updated);
    },
    onClosed: () {
      if (mounted) setState(_leaveAccount);
    },
    signOut: () => _run((repository) async {
      await repository.signOut();
      _leaveAccount();
    }),
  );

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
        accountBusy: _busy,
        personal: serverRecordsEnabled
            ? Scaffold(
                appBar: AppBar(
                  automaticallyImplyLeading: false,
                  centerTitle: false,
                  titleSpacing: 20,
                  title: const _Title('我的'),
                ),
                body: SafeArea(
                  top: false,
                  bottom: false,
                  child: SingleChildScrollView(
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    padding: const EdgeInsets.fromLTRB(22, 8, 22, 28),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 470),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [_space(profile, repo), ..._status()],
                        ),
                      ),
                    ),
                  ),
                ),
              )
            : null,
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
                automaticallyImplyLeading: false,
                centerTitle: false,
                titleSpacing: 20,
                title: const _Title('个人空间'),
                actions: [
                  Padding(
                    padding: const EdgeInsets.only(right: 18),
                    child: IconButton.filled(
                      tooltip: '返回首页',
                      style: IconButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: Leaf.ink,
                      ),
                      onPressed: _busy
                          ? null
                          : () => setState(() => _personal = false),
                      icon: const Icon(Icons.home_outlined, size: 22),
                    ),
                  ),
                ],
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
                        if (!_busy) const AssistantButton(localOnly: true),
                        if (!_busy) PlanEntry(owner, repo),
                        if (!_busy) PersonalTools(owner, repo),
                        if (!_busy &&
                            const bool.fromEnvironment('YY_SERVER_RECORDS'))
                          TextButton(
                            onPressed: () => openPlaylist(context, repo, owner),
                            child: const Text('家庭播单'),
                          ),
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
                        if (!_busy)
                          Wrap(
                            children: [
                              TextButton(
                                onPressed: () => Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                    builder: (_) => LifeTimeline(owner, repo),
                                  ),
                                ),
                                child: const Text('人生档案库'),
                              ),
                              for (final page in const [
                                ('已下载家庭资料', ContentScreen()),
                                ('照护草稿', CareScreen()),
                              ])
                                TextButton(
                                  onPressed: () => Navigator.of(context).push(
                                    MaterialPageRoute<void>(
                                      builder: (_) => page.$2,
                                    ),
                                  ),
                                  child: Text(page.$1),
                                ),
                            ],
                          ),
                        const Text('已在这台设备登录过，可以离线查看本机记录。', style: _hint),
                      ],
                    ] else if (profile != null)
                      _space(profile, repo)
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
    const ExitReader(),
    TextButton(
      onPressed: () => Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => const StoryExport.offline()),
      ),
      child: const Text('离线试读故事包'),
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

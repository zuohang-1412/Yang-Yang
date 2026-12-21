import 'package:yangyang/app/design.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../../../api/transport.dart';
import '../../identity/data/identity_repository.dart';

class BindingScreen extends ConsumerStatefulWidget {
  const BindingScreen({super.key, this.child = false});
  final bool child;
  @override
  ConsumerState<BindingScreen> createState() => _BindingState();
}

class _BindingState extends ConsumerState<BindingScreen> {
  List<JoinChoice> choices = [];
  List<BindingItem> pending = [];
  String message = '', code = '', password = '', phone = '', id = '';
  bool busy = false, existing = false, login = false;
  String nickname = '', repeat = '';
  bool usePhone = false;
  BindingItem? preview;

  void clearForm() {
    preview = null;
    usePhone = existing = false;
    password = repeat = code = phone = nickname = id = message = '';
  }

  @override
  void initState() {
    super.initState();
    if (!widget.child) run(load);
  }

  Future<void> load(IdentityRepository repo) async {
    await repo.authenticated((api, t) async {
      choices = (await api.homeJoins(t)).choices;
      pending = (await api.bindingQueue(t)).items;
    });
  }

  Future<void> run(Future<void> Function(IdentityRepository) task) async {
    if (busy) return;
    setState(() {
      busy = true;
      message = '';
    });
    try {
      await task(ref.read(identityProvider));
    } on ApiFailure catch (e) {
      message = switch (e.code) {
        'profile_conflict' => '已有另一份档案，请先核对，未合并。',
        'login_limited' => '尝试次数过多，请 5 分钟后再试。',
        'invalid_login' => '账号或密码不正确。',
        _ => '未完成，请核对凭据、年龄、监护资格及有效期。',
      };
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget button(String label, Future<void> Function(IdentityRepository) task) =>
      OutlinedButton(
        onPressed: busy ? null : () => run(task),
        child: Text(label),
      );
  Widget field(
    String label,
    ValueChanged<String> change, {
    bool secret = false,
  }) => TextField(
    key: ValueKey(label),
    enabled: !busy,
    obscureText: secret,
    autocorrect: false,
    enableSuggestions: false,
    decoration: InputDecoration(labelText: label),
    onChanged: change,
  );
  List<Widget> parentForm() => [
    const Text('限已核验的 7～17 岁档案，由有代管权的监护人发起。开通码仅交给本人，15 分钟内完成全部复核。'),
    for (final c in choices)
      button('为 ${c.name} 生成开通码', (r) async {
        final issued = await r.authenticated(
          (api, t) =>
              api.startBinding(StartBinding(authorization: c.authorization), t),
        );
        message = '${c.name}\n一次性开通码\n${issued.code}\n请孩子在登录页选择孩子开通。';
      }),
    button('刷新待复核申请', load),
    if (!busy && pending.isEmpty) const Text('暂无待复核申请'),
    for (final p in pending)
      Card(
        child: Column(
          children: [
            Text('${p.name}\n孩子已同意，请核对本人账号 ${p.target}'),
            for (final yes in [true, false])
              button(yes ? '确认绑定 ${p.target}' : '拒绝绑定', (r) async {
                final result = await r.authenticated(
                  (api, t) => api.reviewBinding(
                    BindingVote(ref: p.ref, target: p.target, approve: yes),
                    t,
                  ),
                );
                await load(r);
                message = switch (result.status) {
                  'bound' => '已绑定，沿用原档案',
                  'waiting' => '等待其他监护人复核',
                  _ => '已拒绝',
                };
              }),
          ],
        ),
      ),
  ];
  List<Widget> childForm() => [
    if (preview == null)
      TextButton(
        onPressed: busy
            ? null
            : () => setState(() {
                login = !login;
                message = '';
                clearForm();
              }),
        child: Text(login ? '返回开通' : '已有儿童密码，去登录'),
      ),
    if (login) ...[
      field('秧秧 ID', (v) => id = v.trim()),
      field('儿童密码', (v) => password = v, secret: true),
      button('登录原档案', (r) async {
        final session = await r.childLogin(id, password);
        if (mounted) Navigator.pop(context, session);
      }),
    ] else if (preview == null) ...[
      field('一次性开通码', (v) => code = v.trim()),
      field('档案昵称', (v) => nickname = v.trim()),
      button('核对原档案', (r) async {
        preview = await r.preview(code, nickname);
      }),
    ] else ...[
      Text('请确认这是你的档案\n${preview!.name}'),
      button('不是我，返回', (_) async => clearForm()),
      SwitchListTile(
        value: usePhone,
        title: const Text('用手机号登录'),
        onChanged: busy
            ? null
            : (v) => setState(() {
                usePhone = v;
                if (existing) password = repeat = '';
                existing = false;
                phone = '';
              }),
      ),
      if (usePhone) ...[
        field('手机号', (v) => phone = v.trim()),
        CheckboxListTile(
          title: const Text('使用已有手机账号'),
          value: existing,
          onChanged: busy
              ? null
              : (v) => setState(() {
                  existing = v!;
                  password = repeat = '';
                  message = '';
                }),
        ),
      ] else
        const Text('无需手机号。请自己设置密码，不要告诉别人。'),
      field(
        existing ? '当前登录密码' : '设置密码（至少 10 位）',
        (v) => password = v,
        secret: true,
      ),
      if (!existing) field('再次输入密码', (v) => repeat = v, secret: true),
      button(existing ? '验证密码并同意绑定' : '同意绑定并设置密码', (r) async {
        if (usePhone && !RegExp(r'^1[3-9][0-9]{9}$').hasMatch(phone)) {
          message = '请输入正确的 11 位手机号';
          return;
        }
        if (!existing &&
            (password.trim().runes.length < 10 ||
                password.runes.length > 128 ||
                password != repeat)) {
          message = '请两次输入相同的密码，长度为 10 至 128 位';
          return;
        }
        final result = await r.accept(
          AcceptBinding(
            ref: preview!.ref,
            code: code,
            password: password,
            phone: phone,
            existing: existing,
            consent: true,
          ),
        );
        final method = usePhone ? '手机号' : '秧秧 ID';
        login = !usePhone;
        clearForm();
        message = '请记下秧秧 ID ${result.target}。全部监护人复核后再用$method和密码登录。';
      }),
    ],
  ];
  @override
  Widget build(BuildContext context) {
    ref.watch(identityProvider);
    return Scaffold(
      appBar: AppBar(title: Text(widget.child ? '孩子本人开通与登录' : '原档案绑定')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          const Note(
            Icons.lock_outline_rounded,
            '绑定后档案号不变，父母继续协助，不能读取私人日记。',
            title: '沿用孩子的成长档案',
            tone: Leaf.lake,
            tint: Leaf.sky,
          ),
          if (busy) const LinearProgressIndicator(),
          if (message.isNotEmpty) SelectableText(message),
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 12,
            children: widget.child ? childForm() : parentForm(),
          ),
        ],
      ),
    );
  }
}

import 'package:yangyang/app/design.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../../../api/transport.dart';
import '../../identity/data/identity_repository.dart';

class BindingScreen extends ConsumerStatefulWidget {
  const BindingScreen({super.key, this.bindingCode});
  final String? bindingCode;
  @override
  ConsumerState<BindingScreen> createState() => _BindingState();
}

class _BindingState extends ConsumerState<BindingScreen> {
  List<JoinChoice> choices = [];
  List<BindingItem> pending = [];
  String message = '', password = '', phone = '';
  bool busy = false, existing = false;
  String nickname = '', repeat = '';

  BindingItem? preview;

  void clearForm() {
    preview = null;
    existing = false;
    password = repeat = phone = nickname = message = '';
  }

  @override
  void initState() {
    super.initState();
    if (widget.bindingCode == null) run(load);
  }

  Future<void> load(IdentityRepository repo) async {
    await repo.authenticated((api, t) async {
      choices = (await api.homeJoins(t)).choices;
      final queue = await api.bindingQueue(t);
      choices = [...choices, ...queue.legacy];
      pending = queue.items;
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
    keyboardType: label == '本人手机号' ? TextInputType.phone : null,
    onChanged: change,
  );
  List<Widget> parentForm() => [
    const Text(
      '没有本人手机号时，由家长继续代管。已满 7 岁、未满 18 岁且通过核验的孩子，可由监护人发起绑定。请孩子当面填写本人手机号和密码，15 分钟内完成复核。',
    ),
    for (final c in choices)
      button('为 ${c.name} 绑定本人手机号', (r) async {
        final issued = await r.authenticated(
          (api, t) =>
              api.startBinding(StartBinding(authorization: c.authorization), t),
        );
        if (!mounted) return;
        final target = await Navigator.of(context).push<String>(
          MaterialPageRoute(
            builder: (_) => BindingScreen(bindingCode: issued.code),
          ),
        );
        if (!mounted || target == null) return;
        await load(r);
        message = '孩子已确认账号 $target。请家长复核，全部通过后孩子可用本人手机号和密码登录。';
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
    if (preview == null) ...[
      const Text('请孩子本人核对原档案并填写信息。完成后请把设备交还家长。'),
      field('档案昵称', (v) => nickname = v.trim()),
      button('核对原档案', (r) async {
        preview = await r.preview(widget.bindingCode!, nickname);
      }),
    ] else ...[
      Text('请确认这是你的档案\n${preview!.name}'),
      button('不是我，返回', (_) async => clearForm()),
      field('本人手机号', (v) => phone = v.trim()),
      if (preview!.legacy)
        const Text('请用原儿童账号密码确认，绑定后沿用原账号。')
      else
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
      field(
        existing || preview!.legacy ? '当前登录密码' : '设置密码（至少 10 位）',
        (v) => password = v,
        secret: true,
      ),
      if (!existing && !preview!.legacy)
        field('再次输入密码', (v) => repeat = v, secret: true),
      button(existing || preview!.legacy ? '验证密码并同意绑定' : '同意绑定并设置密码', (
        r,
      ) async {
        if (!RegExp(r'^1[3-9][0-9]{9}$').hasMatch(phone)) {
          message = '请输入正确的 11 位手机号';
          return;
        }
        if (!existing &&
            !preview!.legacy &&
            (password.trim().runes.length < 10 ||
                password.runes.length > 128 ||
                password != repeat)) {
          message = '请两次输入相同的密码，长度为 10 至 128 位';
          return;
        }
        final result = await r.accept(
          AcceptBinding(
            ref: preview!.ref,
            code: widget.bindingCode!,
            password: password,
            phone: phone,
            existing: existing,
            consent: true,
          ),
        );
        if (mounted) Navigator.pop(context, result.target);
      }),
    ],
  ];
  @override
  Widget build(BuildContext context) {
    ref.watch(identityProvider);
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.bindingCode != null ? '孩子本人确认' : '原档案绑定'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          const Note(
            Icons.lock_outline_rounded,
            '开通前，家长只能用自己的账号代记。全部有效监护人确认后，孩子用本人手机号登录，在「我的」设置头像和昵称，从首页进入「我的助手」，点「新建」选「日记」以本人署名写作。原档案和历史保留，家长可继续协助，不能读取私人日记。',
            title: '沿用孩子的成长档案',
            tone: Leaf.lake,
            tint: Leaf.sky,
          ),
          if (busy) const LinearProgressIndicator(),
          if (message.isNotEmpty) SelectableText(message),
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 12,
            children: widget.bindingCode != null ? childForm() : parentForm(),
          ),
        ],
      ),
    );
  }
}

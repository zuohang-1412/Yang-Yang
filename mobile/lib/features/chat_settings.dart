import 'package:material_ui/material_ui.dart';

import '../app/design.dart';
import 'chat_service.dart';
import 'identity/data/identity_repository.dart';

class ChatSettings extends StatefulWidget {
  const ChatSettings(this.connection, this.previous, {super.key});
  final ChatConnection connection;
  final ChatChoice? previous;
  @override
  State<ChatSettings> createState() => _ChatSettingsState();
}

class _ChatSettingsState extends State<ChatSettings> {
  final secret = TextEditingController();
  late final model = TextEditingController(
    text: widget.previous?.model ?? silicon.recommended,
  );
  late bool custom = model.text != silicon.recommended;
  late bool replacing = widget.previous == null;
  late bool agreed = widget.previous?.enabled == true;
  bool busy = false, success = false;
  String? message;
  bool get changedModel =>
      widget.previous != null && model.text.trim() != widget.previous!.model;
  String? get primaryAction {
    if (replacing) return '保存并使用';
    if (changedModel) return '切换并使用此模型';
    if (widget.previous?.enabled == false) return '启用此模型';
    return null;
  }

  int get revision => widget.connection.revision;
  bool get active =>
      mounted && revision == IdentityRepository.sessionRevision.value;
  @override
  void initState() {
    super.initState();
    IdentityRepository.sessionRevision.addListener(accountChanged);
  }

  void accountChanged() {
    if (!active) {
      secret.clear();
      widget.connection.cancel();
      if (mounted) setState(() {});
    }
  }

  @override
  void dispose() {
    IdentityRepository.sessionRevision.removeListener(accountChanged);
    if (busy) {
      widget.connection.cancel();
    }
    secret.dispose();
    model.dispose();
    super.dispose();
  }

  void invalidate() {
    setState(() {
      success = false;
      message = null;
    });
  }

  Future<void> run(Future<void> Function() op) async {
    if (busy || !active) return;
    FocusScope.of(context).unfocus();
    setState(() {
      busy = true;
      message = null;
      success = false;
    });
    try {
      await op();
    } on ChatIssue catch (issue) {
      message = issue.message;
    } catch (_) {
      message = '未能完成操作，请解锁手机并重新核对设置。';
    } finally {
      if (active) setState(() => busy = false);
    }
  }

  Future<void> apply(bool test) => run(() async {
    final value = replacing ? secret.text.trim() : '';
    if (replacing && value.isEmpty) throw const ChatIssue('请填写硅基流动的 API Key。');
    await widget.connection.configure(
      model.text.trim(),
      value,
      adultConsent: agreed,
      test: test,
    );
    if (!mounted || !active) return;
    if (test) {
      setState(() {
        success = true;
        message = primaryAction == null
            ? '连接成功，当前模型可以使用。'
            : '连接成功，点「$primaryAction」后生效。';
      });
    } else {
      Navigator.pop(context, true);
    }
  });

  Future<void> remove() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('删除本机密钥？'),
        content: const Text('删除后，助手将不再调用硅基流动。已保存的待办和提醒不受影响。若要吊销密钥，请到硅基流动操作。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('确认删除', style: TextStyle(color: Leaf.clay)),
          ),
        ],
      ),
    );
    if (yes != true || !active) return;
    await run(() async {
      await widget.connection.erase();
      if (mounted && active) Navigator.pop(context, true);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!active) {
      return const SafeArea(
        child: Padding(padding: EdgeInsets.all(30), child: Text('账号已切换，请返回。')),
      );
    }
    return PopScope<bool>(
      onPopInvokedWithResult: (popped, result) {
        if (popped && busy && result != true) {
          widget.connection.cancel();
        }
      },
      child: SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: SingleChildScrollView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.fromLTRB(22, 8, 22, 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '对话模型',
                        style: Leaf.title.copyWith(fontSize: 22),
                      ),
                    ),
                    CloseButton(onPressed: () => Navigator.pop(context)),
                  ],
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 15,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: Leaf.mint,
                    borderRadius: BorderRadius.circular(18),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              '硅基流动',
                              style: TextStyle(
                                color: Leaf.green,
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              custom
                                  ? '其他对话模型'
                                  : silicon.recommended.split('/').last,
                              style: Leaf.title.copyWith(fontSize: 17),
                            ),
                          ],
                        ),
                      ),
                      TextButton(
                        onPressed: busy
                            ? null
                            : () {
                                setState(() {
                                  custom = !custom;
                                  model.text = custom
                                      ? ''
                                      : silicon.recommended;
                                  message = null;
                                });
                              },
                        child: Text(custom ? '用推荐模型' : '更换'),
                      ),
                    ],
                  ),
                ),
                if (custom) ...[
                  const SizedBox(height: 12),
                  TextField(
                    controller: model,
                    enabled: !busy,
                    autocorrect: false,
                    enableSuggestions: false,
                    maxLength: 120,
                    onChanged: (_) => invalidate(),
                    decoration: const InputDecoration(
                      labelText: '硅基流动模型 ID',
                      hintText: '从模型广场复制对话模型 ID',
                      counterText: '',
                    ),
                  ),
                ],
                const SizedBox(height: 19),
                const Text(
                  '硅基流动 API Key',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 9),
                if (replacing)
                  TextField(
                    controller: secret,
                    enabled: !busy,
                    obscureText: true,
                    autocorrect: false,
                    enableSuggestions: false,
                    enableIMEPersonalizedLearning: false,
                    autofillHints: null,
                    keyboardType: TextInputType.visiblePassword,
                    textInputAction: TextInputAction.done,
                    onChanged: (_) => invalidate(),
                    decoration: const InputDecoration(
                      hintText: '粘贴硅基流动的密钥',
                      prefixIcon: Icon(Icons.key_rounded, size: 21),
                    ),
                  )
                else
                  Row(
                    children: [
                      const Expanded(
                        child: Text('••••••••   已保存在本机', style: Leaf.caption),
                      ),
                      TextButton(
                        onPressed: busy
                            ? null
                            : () => setState(() {
                                replacing = true;
                                message = null;
                                agreed = false;
                              }),
                        child: const Text('更换密钥'),
                      ),
                    ],
                  ),
                if (replacing && widget.previous != null)
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      onPressed: busy
                          ? null
                          : () => setState(() {
                              secret.clear();
                              replacing = false;
                              agreed = widget.previous?.enabled == true;
                              message = null;
                            }),
                      child: const Text('取消更换'),
                    ),
                  ),
                const SizedBox(height: 9),
                const Text(
                  '密钥仅保存在此设备，直接用于硅基流动认证。请勿在聊天框中粘贴密钥。',
                  style: Leaf.caption,
                ),
                const SizedBox(height: 14),
                if (primaryAction == null)
                  const Text(
                    '每次输入（含待办）和主动引用的回复会发给硅基流动，可能产生费用。待办经你确认后才会保存。',
                    style: Leaf.caption,
                  )
                else
                  CheckboxListTile(
                    value: agreed,
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    onChanged: busy
                        ? null
                        : (v) => setState(() {
                            agreed = v == true;
                            message = null;
                          }),
                    title: const Text(
                      '我已满 18 岁，同意在使用此模型时，将每次输入（含待办）和主动引用的回复发给硅基流动。服务商可能按量收费。',
                      style: TextStyle(fontSize: 14, height: 1.55),
                    ),
                  ),
                if (busy)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 8),
                    child: LinearProgressIndicator(),
                  ),
                if (message != null)
                  Semantics(
                    liveRegion: true,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Text(
                        message!,
                        style: TextStyle(
                          color: success ? Leaf.green : Leaf.clay,
                        ),
                      ),
                    ),
                  ),
                const SizedBox(height: 12),
                if (primaryAction case final String action)
                  FilledButton(
                    onPressed:
                        busy ||
                            !agreed ||
                            model.text.trim().isEmpty ||
                            (replacing && secret.text.trim().isEmpty)
                        ? null
                        : () => apply(false),
                    child: Text(action),
                  ),
                TextButton(
                  onPressed: busy || !agreed ? null : () => apply(true),
                  child: const Text('测试连接'),
                ),
                const Text(
                  '测试可跳过，仅发送固定问候语，可能计费。',
                  style: Leaf.caption,
                  textAlign: TextAlign.center,
                ),
                if (widget.previous != null) ...[
                  const Divider(),
                  TextButton(
                    onPressed: busy ? null : remove,
                    child: const Text(
                      '删除本机密钥',
                      style: TextStyle(color: Leaf.clay),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

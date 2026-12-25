import 'package:flutter/services.dart' show TextInputFormatter;
import 'package:material_ui/material_ui.dart';

import '../app/design.dart';
import 'chat_service.dart';
import 'chat_usage.dart';
import 'identity/data/identity_repository.dart';

class ChatSettings extends StatefulWidget {
  const ChatSettings(this.connection, this.previous, {super.key});
  final ChatConnection connection;
  final ChatChoice? previous;
  @override
  State<ChatSettings> createState() => _ChatSettingsState();
}

class _ChatSettingsState extends State<ChatSettings>
    with WidgetsBindingObserver {
  final secret = TextEditingController();
  late final model = TextEditingController(
    text: widget.previous?.model ?? silicon.recommended,
  );
  late bool custom = model.text != silicon.recommended;
  late bool replacing = widget.previous == null;
  int draft = 0;
  late final int opened;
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
    opened = widget.connection.settingsVersion;
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(accountChanged);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      discardDraft();
    }
  }

  void accountChanged() {
    if (!active) discardDraft();
  }

  void discardDraft() {
    draft++;
    widget.connection.cancel();
    secret.clear();
    model.text = widget.previous?.model ?? silicon.recommended;
    if (!mounted) return;
    setState(() {
      custom = model.text != silicon.recommended;
      replacing = widget.previous == null;
      agreed = false;
      message = null;
      success = false;
    });
  }

  void changeModel(bool next) {
    if (busy || next == custom) return;
    setState(() {
      custom = next;
      model.text = next ? '' : silicon.recommended;
      agreed = false;
      message = null;
      success = false;
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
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
    final started = draft;
    FocusScope.of(context).unfocus();
    setState(() {
      busy = true;
      message = null;
      success = false;
    });
    try {
      await op();
    } on ChatIssue catch (issue) {
      if (started == draft) message = issue.message;
    } catch (_) {
      if (started == draft) message = '未能完成操作，请解锁手机并重新核对设置。';
    } finally {
      if (active) setState(() => busy = false);
    }
  }

  Future<void> polish() async {
    if (!active || busy) return;
    final started = draft;
    final saved = widget.previous!;
    final scope = IdentityRepository.receiptScope.value;
    final allowed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('仅润色成人空白模板'),
        content: Text(
          '硅基流动 · ${saved.model}\n本次只发送以下文字，可能计费。不附记录或对话。\n\n$shiftPrompt',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('不发送，手动交接'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('仅授权本次润色'),
          ),
        ],
      ),
    );
    bool valid() =>
        active &&
        started == draft &&
        scope == IdentityRepository.receiptScope.value &&
        opened == widget.connection.settingsVersion;
    if (!valid() || allowed != true) return;
    await run(() async {
      try {
        final answer = await widget.connection.polishShift(saved.model);
        if (valid()) message = '成人模板建议 · 仅供参考，未写入交班清单\n$answer';
      } catch (_) {
        if (valid()) message = '未能取得模板，已发出的请求可能计费。仍可在照护权限逐条手动交接。';
      }
    });
  }

  Future<void> apply(bool test) => run(() async {
    if (opened != widget.connection.settingsVersion) {
      throw const ChatIssue("设置已变化，请返回后重新打开。");
    }
    final started = draft;
    final value = replacing ? secret.text.trim() : '';
    if (replacing && value.isEmpty) throw const ChatIssue('请填写硅基流动的 API Key。');
    await widget.connection.configure(
      model.text.trim(),
      value,
      adultConsent: agreed,
      test: test,
    );
    if (!mounted || !active || started != draft) return;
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
        content: const Text(
          '助手将不再调用硅基流动，取消待发请求并丢弃迟到回复。已发送的请求无法撤回。本机删除不会吊销密钥，请到硅基流动另行吊销。',
        ),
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
                for (final other in [false, true])
                  ListTile(
                    selected: custom == other,
                    selectedTileColor: Leaf.mint,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                    leading: Icon(
                      custom == other
                          ? Icons.radio_button_checked
                          : Icons.radio_button_unchecked,
                    ),
                    title: Text(
                      "${other ? '自定义对话模型' : silicon.recommended.split('/').last} · ${silicon.label}",
                    ),
                    onTap: busy ? null : () => changeModel(other),
                  ),
                if (custom) ...[
                  const SizedBox(height: 12),
                  TextField(
                    controller: model,
                    enableIMEPersonalizedLearning: false,
                    inputFormatters: [
                      TextInputFormatter.withFunction((old, next) {
                        if (!resemblesKey(next.text)) return next;
                        setState(() {
                          agreed = success = false;
                          message = '模型 ID 不能包含密钥，请在 API Key 栏填写。';
                        });
                        return old;
                      }),
                    ],
                    enabled: !busy,
                    autocorrect: false,
                    enableSuggestions: false,
                    maxLength: 120,
                    onChanged: (_) => setState(() {
                      agreed = false;
                      message = null;
                      success = false;
                    }),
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
                              agreed =
                                  !changedModel &&
                                  widget.previous?.enabled == true;
                              message = null;
                            }),
                      child: const Text('取消更换'),
                    ),
                  ),
                const SizedBox(height: 9),
                const Text(
                  '密钥只存本机，仅用于硅基流动认证。请勿粘贴到聊天框。秧秧不收 AI 使用费。保存只核对账号，不调用模型。可跳过测试，不配置也能手动使用。',
                  style: Leaf.caption,
                ),
                const SizedBox(height: 14),
                if (primaryAction == null && agreed)
                  const Text(
                    '每次输入（含待办）和逐次确认的附加内容或引用会发给硅基流动，可能产生费用。待办经你确认后才会保存。',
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
                      '我已满 18 岁，同意在使用此模型时，将每次输入（含待办）和逐次确认的附加内容或引用发给硅基流动。服务商可能按量收费。',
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
                  '可跳过测试，直接保存。测试只发「$connectionSample」不带对话或家庭资料，不保存设置。计入用量和预算，可能收费。',
                  style: Leaf.caption,
                  textAlign: TextAlign.center,
                ),
                if (widget.previous?.enabled == true &&
                    !replacing &&
                    !changedModel &&
                    agreed)
                  TextButton(
                    onPressed: busy ? null : polish,
                    child: const Text('润色成人通用交班模板'),
                  ),
                if (busy)
                  ExternalControls((remove) async {
                    if (!active) return;
                    try {
                      if (remove) {
                        await widget.connection.erase();
                      } else {
                        await widget.connection.disable();
                      }
                      if (context.mounted && active) {
                        Navigator.pop(context, true);
                      }
                    } on ChatIssue catch (e) {
                      if (active) setState(() => message = e.message);
                    }
                  }),
                if (widget.previous != null) ...[
                  const Text('更换密钥需保存后生效，旧密钥请到服务商吊销。', style: Leaf.caption),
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

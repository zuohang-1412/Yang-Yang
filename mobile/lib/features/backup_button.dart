import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import 'backup_copy.dart';

class BackupButton extends StatefulWidget {
  const BackupButton({
    super.key,
    required this.scope,
    required this.owner,
    required this.send,
    required this.snapshot,
    required this.personal,
  });
  final String scope, owner;
  final SendBlock send;
  final Future<String> Function() snapshot;
  final bool personal;
  @override
  State<BackupButton> createState() => _BackupButtonState();
}

class _BackupButtonState extends State<BackupButton>
    with WidgetsBindingObserver {
  String? code;
  String typed = '';
  String result = '';
  bool busy = false, hidden = false;
  int generation = 0;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      generation++;
      setState(() {
        code = null;
        typed = '';
        result = '';
        busy = false;
        hidden = false;
      });
    }
  }

  Future<void> run(String key) async {
    final epoch = ++generation;
    final snapshot = widget.snapshot;
    bool valid() => mounted && epoch == generation;
    setState(() {
      busy = true;
      code = null;
      typed = '';
      hidden = false;
      result = '正在核对范围和原件';
    });
    try {
      final data = await snapshot();
      if (!valid()) return;
      await createArchive(widget.owner, widget.scope, key, utf8.encode(data), (
        request,
      ) {
        if (!valid() && request.action != "cancel") {
          throw StateError("cancelled");
        }
        return widget.send(request);
      }, () async => valid() && await snapshot() == data && valid());
      if (valid()) {
        result =
            '${DateTime.now().toLocal().toString().substring(0, 16)} · 缺件 0 · 加密副本读回一致，异机待核验。未备份';
      }
    } on MissingOriginals catch (e) {
      if (valid()) {
        result = "未备份 · 缺件 ${e.reasons.length}\n${e.reasons.join("\n")}";
      }
    } on FormatException {
      if (valid()) result = '缺件或内容损坏，请核对原件。未备份';
    } catch (_) {
      if (valid()) result = '范围变化、没有可用内容或传输中断，请重新核对。未备份';
    } finally {
      if (valid()) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      Text('${widget.scope} · AES-256-GCM · 隔离服务 · 异机待核验'),
      if (code == null)
        OutlinedButton(
          onPressed: busy
              ? null
              : () {
                  if (widget.personal) {
                    setState(() {
                      code = recoveryCode();
                      result = '';
                    });
                  } else {
                    run(recoveryCode());
                  }
                },
          child: const Text('创建秧秧备份'),
        )
      else if (!hidden) ...[
        const Text('请离线抄录本次个人恢复密钥。丢失后无法仅凭账号恢复。'),
        Text(code!, key: const ValueKey('recovery-code')),
        TextButton(
          onPressed: () => setState(() => hidden = true),
          child: const Text('已抄录，隐藏并核对'),
        ),
      ] else ...[
        TextField(
          obscureText: true,
          enableSuggestions: false,
          autocorrect: false,
          decoration: const InputDecoration(labelText: '重新输入恢复密钥'),
          onChanged: (value) => typed = value,
        ),
        TextButton(
          onPressed: () {
            if (code != null && typed == code) {
              run(typed);
            } else {
              setState(() => result = '密钥不一致');
            }
          },
          child: const Text('确认并传输'),
        ),
      ],
      if (code != null)
        TextButton(
          onPressed: () => setState(() {
            code = null;
            typed = '';
            hidden = false;
            result = '';
          }),
          child: const Text('取消'),
        ),
      Text(result),
    ],
  );
}

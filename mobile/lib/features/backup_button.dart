import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'backup_copy.dart';
import 'backup_manifest.dart';
import '../api/transport.dart' show ApiFailure;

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
  final Future<({BackupPlan plan, SourceManifest manifest})> Function()
  snapshot;
  final bool personal;
  @override
  State<BackupButton> createState() => _BackupButtonState();
}

class _BackupButtonState extends State<BackupButton>
    with WidgetsBindingObserver {
  String? code, reference;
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
        reference = null;
        busy = false;
        hidden = false;
      });
    }
  }

  Future<void> run([String? key]) async {
    final epoch = ++generation;
    final snapshot = widget.snapshot;
    bool valid() => mounted && epoch == generation;
    setState(() {
      busy = true;
      reference = null;
      code = null;
      typed = '';
      hidden = false;
      result = '正在核对范围和原件';
    });
    try {
      final source = await snapshot();
      final data = source.plan;
      if (!valid()) return;
      if (widget.personal && key == null) {
        code = recoveryCode();
        result =
            '预计 ${data.length} 字节 · ${archiveParts(widget.scope, data.length)} 块';
        return;
      }
      final info = await transferArchive(
        widget.owner,
        widget.scope,
        key ?? '',
        data.length,
        data.write,
        (request) {
          if (!valid() && request.action != "cancel") {
            throw StateError("cancelled");
          }
          return widget.send(request);
        },
        () async =>
            valid() && (await snapshot()).plan.stamp == data.stamp && valid(),
        active: valid,
      );
      if (valid()) {
        reference = source.manifest.code(
          info.archive,
          widget.owner,
          widget.scope,
        );
        result =
            '${source.manifest.counts} · 编号 ${info.archive}\n'
            '${DateTime.now().toLocal().toString().substring(0, 16)} · 缺件 0 · 加密副本读回一致，异机待核验。未备份';
      }
    } on ArchiveTooLarge catch (e) {
      if (valid()) result = e.message;
    } on ApiFailure catch (e) {
      if (valid()) {
        result = e.code == 'backup_capacity'
            ? capacityHint(widget.scope)
            : '服务暂不可用或权限已变，请联网重新核对。原件和已有副本保留。';
      }
    } on FileSystemException {
      if (valid()) result = '无法暂存加密分块，请检查本机可用空间后重试。原件和已有副本保留。';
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
          onPressed: busy ? null : () => run(),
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
            reference = null;
          }),
          child: const Text('取消'),
        ),
      Text(result),
      if (reference != null) ...[
        const Text('请离线抄录源清单核对码，与副本编号一同交给独立验证端。离页后不再显示。'),
        Text(reference!, key: ValueKey('source-manifest-${widget.scope}')),
      ],
    ],
  );
}

import 'package:material_ui/material_ui.dart';

import 'identity/data/identity_repository.dart';

class PersonalTools extends StatelessWidget {
  const PersonalTools(this.owner, this.repository, {super.key});
  final String owner;
  final IdentityRepository repository;

  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
    icon: const Icon(Icons.lock_outline),
    label: const Text('小家 · 个人工具'),
    onPressed: () =>
        Navigator.of(context)
            .push(MaterialPageRoute<void>(builder: (_) => _ToolsPage(this))),
  );
}

class _ToolsPage extends StatefulWidget {
  const _ToolsPage(this.entry);
  final PersonalTools entry;
  @override
  State<_ToolsPage> createState() => _ToolsState();
}

class _ToolsState extends State<_ToolsPage> with WidgetsBindingObserver {
  final revision = IdentityRepository.sessionRevision.value;
  final signals = Listenable.merge([
    IdentityRepository.sessionRevision,
    IdentityRepository.receiptScope,
  ]);
  PersonalStage? stage;
  bool busy = false, locked = false, failed = false;

  @override
  void initState() {
    super.initState();
    signals.addListener(lock);
    WidgetsBinding.instance.addObserver(this);
    update();
  }

  void lock() => setState(() {
    locked = true;
    stage = null;
  });

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) lock();
  }

  @override
  void dispose() {
    signals.removeListener(lock);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> update([PersonalStage? choice]) async {
    if (busy || locked) return;
    setState(() {
      busy = true;
      failed = false;
    });
    try {
      final entry = widget.entry;
      final value = await entry.repository.personalStage(
        entry.owner,
        revision,
        select: choice,
      );
      if (mounted && !locked) setState(() => stage = value);
    } catch (_) {
      if (mounted) {
        setState(() {
          failed = true;
          stage = null;
        });
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('个人工具')),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          if (locked)
            const Text('请返回后重新打开个人工具')
          else if (failed) ...[
            const Text('无法确认当前设置，请重试'),
            OutlinedButton(onPressed: update, child: const Text('重新读取')),
          ] else if (stage == null)
            const Center(child: CircularProgressIndicator())
          else ...[
            Text(switch (stage!) {
              PersonalStage.off => '入口已关闭',
              PersonalStage.preparing => '当前入口 · 备孕',
              PersonalStage.pregnant => '当前入口 · 孕期',
            }, style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 12),
            const Text('仅保存在这台设备的本人账号下。随时可以切换或暂停，无需说明原因。'),
            const SizedBox(height: 8),
            const Text('不会通知家人、创建孩子档案或开启健康共享。选择仅用于显示入口，不作健康判断。'),
            const SizedBox(height: 24),
            for (final item in [
              PersonalStage.preparing,
              PersonalStage.pregnant,
            ])
              if (stage != item)
                OutlinedButton(
                  onPressed: busy ? null : () => update(item),
                  child: Text(
                    item == PersonalStage.preparing ? '选择备孕' : '选择孕期',
                  ),
                ),
            if (stage != PersonalStage.off)
              TextButton(
                onPressed: busy ? null : () => update(PersonalStage.off),
                child: const Text('暂停并关闭入口'),
              ),
          ],
        ],
      ),
    ),
  );
}

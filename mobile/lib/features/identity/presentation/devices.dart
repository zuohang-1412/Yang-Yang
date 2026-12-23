import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../data/identity_repository.dart';

class Devices extends ConsumerStatefulWidget {
  const Devices({super.key});
  @override
  ConsumerState<Devices> createState() => _DevicesState();
}

class _DevicesState extends ConsumerState<Devices> {
  final revision = IdentityRepository.sessionRevision.value;
  bool get current =>
      mounted && revision == IdentityRepository.sessionRevision.value;
  DeviceBoard? board;
  bool busy = false;
  String? notice;

  @override
  void initState() {
    super.initState();
    IdentityRepository.sessionRevision.addListener(lock);
    refresh();
  }

  void lock() {
    if (mounted) setState(() => board = null);
  }

  @override
  void dispose() {
    IdentityRepository.sessionRevision.removeListener(lock);
    super.dispose();
  }

  Future<void> refresh([
    DeviceApproval? approval,
    DeviceRevocation? removal,
  ]) async {
    if (!current || busy) return;
    setState(() {
      busy = true;
      notice = null;
    });
    try {
      final repo = ref.read(identityProvider);
      if (approval != null) {
        await repo.authenticated((api, t) => api.approveDevice(approval, t));
      }
      if (removal != null) {
        await repo.authenticated((api, t) {
          if (!current) throw StateError('session changed');
          return api.revokeDevice(removal, t);
        });
      }
      if (!current) return;
      final data = await repo.authenticated((api, t) => api.deviceBoard(t));
      if (current) {
        setState(() {
          board = data;
          if (approval != null) notice = '已开通设备同步';
          if (removal != null) notice = '已撤销设备访问';
        });
      }
    } catch (_) {
      if (current) {
        setState(() {
          board = null;
          notice = '未能确认结果，请检查密码和网络，设备忙时稍后重试，刷新核对设备状态。';
        });
      }
    } finally {
      if (current) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  String label(DeviceInfo d) =>
      '${d.device == "ios" ? "iPhone" : "Android"} · ${d.code}';

  String identity(DeviceInfo d) =>
      '${d.device == "ios" ? "iPhone" : "Android"} · ${d.sessionId.substring(0, 8)}';

  Future<void> revoke(DeviceInfo d) async {
    var password = '';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('撤销设备访问？'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(identity(d)),
            const Text('这次登录将失效，重连后也不能读写或刷新。其他设备和亲属关系不变。此前已保存的副本不能远程收回。'),
            TextField(
              obscureText: true,
              enableSuggestions: false,
              autocorrect: false,
              onChanged: (v) => password = v,
              decoration: const InputDecoration(labelText: '再次输入本人密码'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('确认撤销'),
          ),
        ],
      ),
    );
    if (confirmed == true && current) {
      await refresh(
        null,
        DeviceRevocation(password: password, sessionId: d.sessionId),
      );
    }
  }

  Future<void> review(DeviceInfo device, bool recover) async {
    var password = '';
    final proof = await showDialog<DeviceApproval>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(recover ? '恢复本机同步' : '批准新设备'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label(device)),
            Text(
              recover ? '当前没有在线有效的可信会话。请核对本机识别码。' : '请当面核对新机显示的识别码。陌生请求请取消。',
            ),
            const Text(
              '此设备可发送和撤销本人有权同步的生活文字。接收需在私人日记中按家庭另行确认，默认不带入旧分享。恢复本人分享需单独确认。家庭成员不变，不解锁私密备份。',
            ),
            TextField(
              obscureText: true,
              enableSuggestions: false,
              autocorrect: false,
              onChanged: (v) => password = v,
              decoration: const InputDecoration(labelText: '再次输入本人密码'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(
              dialog,
              DeviceApproval(
                password: password,
                recover: recover,
                code: device.code,
              ),
            ),
            child: const Text('验证并开通'),
          ),
        ],
      ),
    );
    if (mounted && proof != null) await refresh(proof);
  }

  @override
  Widget build(BuildContext context) {
    if (!current) return const Scaffold(body: Center(child: Text('登录已变更，请返回')));
    final data = board;
    return Scaffold(
      appBar: AppBar(
        title: const Text('我的设备'),
        actions: [
          IconButton(
            onPressed: busy ? null : () => refresh(),
            icon: const Icon(Icons.refresh),
            tooltip: '刷新设备',
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          if (!current || busy) const LinearProgressIndicator(),
          if (notice != null) Text(notice!),
          if (data != null) ...[
            Text('本机登录 · ${identity(data.here)}'),
            if (data.here.trusted) ...[
              const Text('本机已获准同步'),
              if (data.pending.isEmpty) const Text('暂无待核对设备'),
              for (final d in data.pending)
                ListTile(
                  title: Text(label(d)),
                  subtitle: const Text('核对新设备'),
                  onTap: busy ? null : () => review(d, false),
                ),
              for (final d in data.others)
                ListTile(
                  title: Text(identity(d)),
                  subtitle: Text(d.trusted ? '已开通同步' : '待核对'),
                  trailing: TextButton(
                    onPressed: busy ? null : () => revoke(d),
                    child: const Text('撤销访问'),
                  ),
                ),
            ] else ...[
              Text('本机识别码 · ${label(data.here)}'),
              if (data.canRecover)
                OutlinedButton(
                  onPressed: busy ? null : () => review(data.here, true),
                  child: const Text('恢复本机同步'),
                )
              else
                const Text('请在已获准的设备打开「个人空间 → 我的设备」，核对识别码并批准，再刷新本页。'),
            ],
            const SizedBox(height: 20),
            const Text('退出后本次设备资格失效。所有可信会话退出或到期后，可用本人密码重新验证恢复同步。'),
          ],
        ],
      ),
    );
  }
}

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
  DeviceBoard? board;
  bool busy = false;
  String? notice;

  @override
  void initState() {
    super.initState();
    refresh();
  }

  Future<void> refresh([DeviceApproval? approval]) async {
    if (busy) return;
    setState(() {
      busy = true;
      notice = null;
    });
    try {
      final repo = ref.read(identityProvider);
      if (approval != null) {
        await repo.authenticated((api, t) => api.approveDevice(approval, t));
      }
      final data = await repo.authenticated((api, t) => api.deviceBoard(t));
      if (mounted) {
        setState(() {
          board = data;
          if (approval != null) notice = '已开通设备同步';
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          board = null;
          notice = '未能确认结果，请检查密码和网络，刷新核对设备状态。';
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  String label(DeviceInfo d) =>
      '${d.device == "ios" ? "iPhone" : "Android"} · ${d.code}';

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
              '此设备可发送和撤销本人有权同步的生活文字。接收需在私人日记中按家庭另行确认，不带入旧分享。家庭成员不变，不解锁私密备份。',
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
          if (busy) const LinearProgressIndicator(),
          if (notice != null) Text(notice!),
          if (data != null) ...[
            if (data.here.trusted) ...[
              const Text('本机已获准同步'),
              if (data.pending.isEmpty) const Text('暂无待核对设备'),
              for (final d in data.pending)
                ListTile(
                  title: Text(label(d)),
                  subtitle: const Text('核对新设备'),
                  onTap: busy ? null : () => review(d, false),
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

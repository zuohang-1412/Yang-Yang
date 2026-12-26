import 'dart:async';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:material_ui/material_ui.dart';

import '../api/client.g.dart';
import '../api/transport.dart';

const indexEdition = 'US-20261226-1';
const indexUrl =
    'https://www.fda.gov/drugs/drug-safety-and-availability/drug-recalls';
const _cache = 'public.fda.index';
const _revokedKey = 'public.fda.withdrawn.$indexEdition';
final _revoked = ValueNotifier(false);
final _review = DateTime.utc(2026, 12, 26);
final _expiry = DateTime.utc(2027, 1, 26);

bool verified(String edition, String source, String status, DateTime now) =>
    edition == indexEdition &&
    source == indexUrl &&
    status == 'active' &&
    !now.isBefore(_review) &&
    now.isBefore(_expiry);

class KnowledgePage extends StatefulWidget {
  const KnowledgePage({super.key, this.transport, this.clock});
  final Transport? transport;
  final DateTime Function()? clock;
  @override
  State<KnowledgePage> createState() => _KnowledgeState();
}

class _KnowledgeState extends State<KnowledgePage> with WidgetsBindingObserver {
  static const vault = FlutterSecureStorage();
  late final link = widget.transport ?? Transport();
  late final api = ApiClient(link);
  DateTime get now => (widget.clock ?? DateTime.now)().toUtc();
  bool active = false, cached = false, foreground = true, sending = false;
  String state = '正在核对目录', feedback = '';
  Timer? timer;
  int generation = 0;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _revoked.addListener(stop);
    unawaited(refresh());
  }

  @override
  void dispose() {
    generation++;
    timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _revoked.removeListener(stop);
    if (widget.transport == null) link.close();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    foreground = s == AppLifecycleState.resumed;
    if (foreground) {
      unawaited(refresh());
    } else {
      generation++;
      timer?.cancel();
      setState(() {
        active = false;
        state = '返回后重新核对';
      });
    }
  }

  void stop() {
    generation++;
    timer?.cancel();
    setState(() {
      active = false;
      cached = false;
      state = '已撤回，相关建议失效';
    });
  }

  Future<void> refresh() async {
    if (_revoked.value) {
      stop();
      return;
    }
    final current = ++generation;
    timer?.cancel();
    setState(() {
      active = false;
      state = '正在核对目录';
    });
    var message = '离线或更新校验失败';
    var valid = false;
    var history = false;
    try {
      final item = await api.knowledgeIndex();
      // A delayed revocation still applies to the same edition on a new route.
      if (item.edition == indexEdition && item.status == 'withdrawn') {
        _revoked.value = true;
        await vault.write(key: _revokedKey, value: '1');
        return;
      }
      if (current != generation) return;
      if (await vault.read(key: _revokedKey) == '1') {
        _revoked.value = true;
        return;
      }
      if (current != generation) return;
      valid = verified(item.edition, item.source, item.status, now);
      if (valid) {
        message = '目录校验通过';
        await vault.write(key: _cache, value: indexEdition);
        history = true;
      } else {
        message = item.status == 'withdrawn'
            ? '已撤回，相关建议失效'
            : !now.isBefore(_expiry)
            ? '已过期，相关建议失效'
            : '来源或版本不明，相关建议失效';
      }
    } catch (_) {
      valid = false;
      message = '离线或更新校验失败';
      try {
        history =
            await vault.read(key: _revokedKey) == null &&
            await vault.read(key: _cache) == indexEdition &&
            !now.isBefore(_review);
      } catch (_) {
        history = false;
      }
    }
    if (current != generation) return;
    if (valid && (!now.isBefore(_expiry) || now.isBefore(_review))) {
      valid = false;
      message = '日期无效，相关建议失效';
    }
    setState(() {
      active = valid;
      cached = history;
      state = message;
    });
    if (active) {
      final remaining = _expiry.difference(now);
      timer = Timer(
        remaining < const Duration(minutes: 1)
            ? remaining
            : const Duration(minutes: 1),
        refresh,
      );
    }
  }

  Future<void> report(String reason) async {
    if (sending) return;
    setState(() {
      sending = true;
      feedback = '提交中';
    });
    var result = '提交失败，请重试';
    try {
      await api.reportIndex(IndexReport(edition: indexEdition, reason: reason));
      result = '开发服务已收到纠错，待人工核对';
    } catch (_) {}
    if (mounted) {
      setState(() {
        sending = false;
        feedback = result;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final visible =
        active && foreground && now.isBefore(_expiry) && !now.isBefore(_review);
    return Scaffold(
      appBar: AppBar(title: const Text('核对知识来源并纠错')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('药品召回公告', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 12),
            Text(state),
            if (visible) ...[
              const Text('美国 FDA · Drug Recalls\n仅适用于美国药品召回公告查询，不判断个人用药。'),
              const SelectableText(indexUrl),
              const Text(
                '目录 $indexEdition\n入口更新与复核均为 2026-12-26，至 2027-01-26 00:00 UTC 失效。仅核对入口，未审定公告内容。',
              ),
              const Text('建议按产品与批号回原机构复查公告。'),
            ] else if (cached)
              const Text('上次已核目录 $indexEdition · 美国 · 2026-12-26')
            else
              const Text('资料不可用'),
            const Text('复查及公告以原机构为准。不会更改用药、实测或手记。'),
            OutlinedButton(
              onPressed: foreground ? refresh : null,
              child: const Text('重新核对'),
            ),
            const Divider(),
            const Text('反馈目录问题'),
            const Text('仅向开发服务发送内置目录版本和所选原因，不附账号或健康资料。'),
            for (final reason in ['链接失效', '范围有误', '公告已变更'])
              TextButton(
                onPressed: sending ? null : () => report(reason),
                child: Text(reason),
              ),
            Text(feedback),
          ],
        ),
      ),
    );
  }
}

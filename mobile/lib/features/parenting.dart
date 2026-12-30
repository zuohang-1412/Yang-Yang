import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:material_ui/material_ui.dart';

import '../api/client.g.dart';
import '../api/transport.dart';
import 'identity/data/identity_repository.dart';

final parentingTransport = Provider.autoDispose<Transport>((ref) {
  final link = Transport();
  ref.onDispose(link.close);
  return link;
});

const _sleep = {
  '新生儿': ('0–3 个月', '14–17 小时'),
  '婴儿': ('4–12 个月', '12–16 小时，含午睡'),
  '幼儿': ('1–2 岁', '11–14 小时，含午睡'),
  '学龄前': ('3–5 岁', '10–13 小时，含午睡'),
};

class Parenting extends StatefulWidget {
  const Parenting({super.key, this.clock, this.transport});
  final Transport? transport;
  final DateTime Function()? clock;

  @override
  State<Parenting> createState() => _ParentingState();
}

class _ParentingState extends State<Parenting> with WidgetsBindingObserver {
  final field = TextEditingController();
  final signals = Listenable.merge([
    IdentityRepository.sessionRevision,
    IdentityRepository.receiptScope,
  ]);
  String stage = '全部';
  String? opened;
  var reports = <String, String>{};
  late final link = widget.transport ?? Transport();
  late final api = ApiClient(link);
  static const edition = 'CDC-20240515-1';
  Set<String> allowed = {};
  int generation = 0;
  Timer? poll;
  bool offline = false;
  Future<void> sync() async {
    final ticket = ++generation;
    poll?.cancel();
    if (!visible || expired) return;
    Set<String> next = {};
    bool failed = false;
    try {
      final index = await api.parentingIndex().timeout(
        const Duration(seconds: 5),
      );
      if (index.edition == edition) next = index.stages.split(',').toSet();
    } catch (_) {
      failed = true;
    }
    if (!mounted || ticket != generation) return;
    setState(() {
      offline = failed;
      allowed = next;
      if (!next.contains(opened)) opened = null;
    });
    poll = Timer(const Duration(seconds: 15), sync);
  }

  Future<void> report(String s, String reason) async {
    final key = '$s/$reason';
    final entry = reports;
    setState(() => entry[key] = '正在提交');
    String result;
    try {
      await api.reportParenting(
        ParentingReport(edition: edition, stage: s, reason: reason),
      );
      result = '开发服务已收件 · $edition · $s睡眠 · $reason';
    } catch (_) {
      result = '未确认收件，请重试';
    }
    if (mounted && identical(entry, reports)) {
      setState(() => entry[key] = result);
    }
  }

  Timer? timer;
  bool expired = false, visible = true;
  DateTime get now => (widget.clock ?? DateTime.now)();
  final end = DateTime.utc(2027, 1, 31);
  @override
  void initState() {
    super.initState();
    signals.addListener(reset);
    WidgetsBinding.instance.addObserver(this);

    refresh();
  }

  void refresh() {
    timer?.cancel();
    final remaining = end.difference(now);
    expired = expired || remaining <= Duration.zero;
    if (!expired) {
      timer = Timer(remaining, () {
        setState(() => expired = true);
      });
    }
    allowed = {};
    sync();
    setState(() => opened = null);
  }

  void reset() {
    field.clear();
    reports = {};
    stage = '全部';
    refresh();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    visible = state == AppLifecycleState.resumed;
    refresh();
  }

  @override
  void dispose() {
    timer?.cancel();
    poll?.cancel();
    if (widget.transport == null) link.close();
    signals.removeListener(reset);
    WidgetsBinding.instance.removeObserver(this);

    field.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final query = field.text.trim();
    final active =
        visible &&
        !expired &&
        !now.isBefore(DateTime.utc(2026, 12, 30, 20, 10)) &&
        now.isBefore(end);
    final results = _sleep.keys.where(
      (s) =>
          active &&
          allowed.contains(s) &&
          (stage == '全部' || stage == s) &&
          ('$s睡眠 ${_sleep[s]!.$1}').contains(query),
    );
    return Scaffold(
      appBar: AppBar(title: const Text('育儿知识百科')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextButton(
              onPressed: sync,
              child: Text(offline ? '目录不可用，重试' : '刷新公开目录'),
            ),
            const Text('本机资料仅供科普。有持续睡眠问题请咨询医生。'),
            TextField(
              controller: field,
              enableSuggestions: false,
              autocorrect: false,
              enableIMEPersonalizedLearning: false,
              decoration: const InputDecoration(labelText: '搜索育儿知识，例如睡眠'),
              onChanged: (_) => setState(() => opened = null),
            ),
            Wrap(
              spacing: 8,
              children: [
                for (final s in ['全部', ..._sleep.keys])
                  ChoiceChip(
                    label: Text(s),
                    selected: stage == s,
                    onSelected: (_) {
                      FocusScope.of(context).unfocus();
                      setState(() {
                        stage = s;
                        opened = null;
                      });
                    },
                  ),
              ],
            ),
            Text(query.isEmpty ? '推荐阅读' : '搜索结果'),
            if (results.isEmpty) const Text('暂无匹配的有效资料'),
            for (final s in results) ...[
              ListTile(
                title: Text('$s睡眠 · ${_sleep[s]!.$1}'),
                subtitle: Text('每日建议 ${_sleep[s]!.$2}'),
                trailing: Icon(
                  opened == s ? Icons.expand_less : Icons.expand_more,
                ),
                onTap: () => setState(() => opened = opened == s ? null : s),
              ),
              if (opened == s) ...[
                SelectableText(
                  '发布机构：美国疾病控制与预防中心（CDC）\n适用范围：${_sleep[s]!.$1}，一般人群\n原文 About Sleep · 更新 2024-05-15\nhttps://www.cdc.gov/sleep/about/index.html\n复核 2026-12-31（北京时间） · 2027-01-31 00:00 UTC 停显',
                ),
                const Text('反馈纠错 · 只发送公开阶段、资料版本和所选问题'),
                for (final reason in ['时长存疑', '链接失效', '范围有误']) ...[
                  TextButton(
                    onPressed:
                        reports['$s/$reason'] == '正在提交' ||
                            (reports['$s/$reason']?.startsWith('开发服务') ?? false)
                        ? null
                        : () => report(s, reason),
                    child: Text('提交$reason'),
                  ),
                  if (reports['$s/$reason'] != null)
                    Text(reports['$s/$reason']!),
                ],
              ],
            ],
          ],
        ),
      ),
    );
  }
}

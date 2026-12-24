import 'package:material_ui/material_ui.dart';

import 'chat_service.dart';
import 'chat_vault.dart' show UsageLedger;

typedef _Row = Map<String, dynamic>;

class ChatUsage extends StatefulWidget {
  const ChatUsage(this.connection, this.choice, {super.key});
  final ChatConnection connection;
  final ChatChoice? choice;
  @override
  State<ChatUsage> createState() => _ChatUsageState();
}

class _ChatUsageState extends State<ChatUsage> {
  late final ledger = UsageLedger(widget.connection.owner);
  late Future<List<_Row>> rows = ledger.read();
  String month = DateTime.now().toIso8601String().substring(0, 7);
  bool removing = false;
  @override
  Widget build(BuildContext context) => Dialog.fullscreen(
    child: Scaffold(
      appBar: AppBar(title: const Text('AI 使用中心')),
      body: FutureBuilder(
        future: rows,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return const Center(child: Text('无法读取用量，请核对服务商账单'));
          }
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          final all = snapshot.requireData;
          final months = {
            month,
            DateTime.now().toIso8601String().substring(0, 7),
            for (final r in all) (r['time'] as String).substring(0, 7),
          }.toList()..sort((a, b) => b.compareTo(a));
          final groups = <String, List<_Row>>{};
          for (final r in all) {
            if (r['time'].startsWith(month)) {
              (groups['${r['provider']} · ${r['model']}'] ??= []).add(r);
            }
          }
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Text(
                '当前 · ${widget.connection.provider.label} · ${widget.choice?.model ?? "未选择"}',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              if (widget.choice?.enabled != true) const Text('外部对话未开启'),
              const Text('仅统计本机本人发出的请求，含连接测试。按发起时本地月份归档。费用以服务商账单为准。'),
              DropdownButton<String>(
                value: month,
                items: [
                  for (final m in months)
                    DropdownMenuItem(value: m, child: Text(m)),
                ],
                onChanged: (m) => setState(() {
                  month = m!;
                  removing = false;
                }),
              ),
              if (groups.isEmpty) const Text('该月暂无调用记录'),
              for (final g in groups.entries)
                _ModelUsage(g.key, g.value, key: ValueKey(month + g.key)),
              if (all.isNotEmpty) ...[
                if (removing)
                  const Text('清除本人本机全部月份的用量和授权记录？此操作无法撤销，不影响服务商账单。'),
                if (removing)
                  TextButton(
                    onPressed: () => setState(() => removing = false),
                    child: const Text('取消'),
                  ),
                TextButton(
                  onPressed: () {
                    if (!removing) {
                      setState(() => removing = true);
                      return;
                    }
                    setState(() {
                      removing = false;
                      rows = ledger.clear().then((_) => ledger.read());
                      month = DateTime.now().toIso8601String().substring(0, 7);
                    });
                  },
                  child: Text(removing ? '确认清除' : '清除本机全部用量记录'),
                ),
              ],
            ],
          );
        },
      ),
    ),
  );
}

String usageEstimate(int? input, int? output, String a, String b) {
  final x = double.tryParse(a), y = double.tryParse(b);
  if (input == null ||
      output == null ||
      x == null ||
      y == null ||
      !x.isFinite ||
      !y.isFinite ||
      x < 0 ||
      y < 0) {
    return '未知';
  }
  final fee = (input * x + output * y) / 1000000;
  if (!fee.isFinite) return '未知';
  return fee > 0 && fee < 0.000001
      ? '低于 ¥0.000001'
      : '¥${fee.toStringAsFixed(6)}';
}

class _ModelUsage extends StatefulWidget {
  const _ModelUsage(this.name, this.rows, {super.key});
  final String name;
  final List<_Row> rows;
  @override
  State<_ModelUsage> createState() => _ModelUsageState();
}

class _ModelUsageState extends State<_ModelUsage> {
  String input = '', output = '';
  @override
  Widget build(BuildContext context) {
    final pending = widget.rows.where((r) => r['state'] == '结果未知').length;
    final rows = widget.rows.where((r) => r['state'] != '结果未知').toList();
    int? sum(String field) => rows.isEmpty
        ? null
        : rows.any((r) => r[field] == null)
        ? null
        : rows.fold<int>(0, (n, r) => n + (r[field] as int));
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.name, style: Theme.of(context).textTheme.titleMedium),
            if (pending > 0) Text('另有 $pending 条在途或中断记录，是否送达未知，未计入合计，请核对账单'),
            Text('调用 ${rows.length} 次 · Token ${sum("total") ?? "未知"}'),
            Text('输入 ${sum("input") ?? "未知"} · 输出 ${sum("output") ?? "未知"}'),
            Text(
              '费用估算 · ${usageEstimate(sum("input"), sum("output"), input, output)}',
            ),
            ExpansionTile(
              title: const Text('按服务商单价试算'),
              children: [
                const Text(
                  '输入和输出分别按 Token 数 × 每百万单价 ÷ 100 万后相加。按本月统一单价，不含折扣，单价不保存。',
                ),
                for (final i in [true, false])
                  TextField(
                    decoration: InputDecoration(
                      labelText: '${i ? "输入" : "输出"}单价（元／百万 Token）',
                    ),
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    onChanged: (s) => setState(() {
                      if (i) {
                        input = s;
                      } else {
                        output = s;
                      }
                    }),
                  ),
              ],
            ),
            const Text('授权记录'),
            for (final r in widget.rows)
              ExpansionTile(
                title: Text('${r["category"]} · ${r["state"]}'),
                subtitle: Text(
                  '${(r["time"] as String).substring(0, 19).replaceFirst("T", " ")} · ${r["basis"]}',
                ),
                children: [
                  Text(
                    'Token ${r["total"] ?? "未知"} · 输入 ${r["input"] ?? "未知"} · 输出 ${r["output"] ?? "未知"}',
                  ),
                  Text(
                    '费用估算 · ${usageEstimate(r["input"], r["output"], input, output)}',
                  ),
                  Text('本机调用编号 ${r["id"]}'),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

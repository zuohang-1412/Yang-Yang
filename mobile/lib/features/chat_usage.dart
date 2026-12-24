import 'package:material_ui/material_ui.dart';

import 'chat_service.dart';
import 'chat_vault.dart' show UsageLedger, MonthlyBudget, BudgetData;

typedef _Row = Map<String, dynamic>;

String _modelLabel(Object? value) =>
    value is String && validModel(value) ? value : '模型 ID 已隐藏';

class ChatUsage extends StatefulWidget {
  const ChatUsage(this.connection, this.choice, {this.stop, super.key});
  final ChatConnection connection;
  final ChatChoice? choice;
  final void Function(bool)? stop;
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
      bottomNavigationBar: widget.stop == null
          ? null
          : SafeArea(child: ExternalControls(widget.stop!)),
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
              (groups['${r['provider']} · ${_modelLabel(r['model'])}'] ??= [])
                  .add(r);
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
              _BudgetPanel(widget.connection, widget.choice?.model),
              if (groups.isEmpty) const Text('该月暂无调用记录'),
              for (final g in groups.entries)
                _ModelUsage(g.key, g.value, key: ValueKey(month + g.key)),
              if (all.isNotEmpty) ...[
                if (removing)
                  const Text('清除本人本机全部月份的用量和授权记录？此操作无法撤销，保留预算累计与在途，不影响服务商账单。'),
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

class _BudgetPanel extends StatefulWidget {
  const _BudgetPanel(this.connection, this.model);
  final ChatConnection connection;
  final String? model;
  @override
  State<_BudgetPanel> createState() => _BudgetPanelState();
}

class _BudgetPanelState extends State<_BudgetPanel> {
  late final budget = MonthlyBudget(widget.connection.owner);
  late Future<BudgetData> data = budget.read();
  final fields = List.generate(5, (_) => TextEditingController());
  bool busy = false;
  String note = '';
  @override
  void dispose() {
    for (final f in fields) {
      f.dispose();
    }
    super.dispose();
  }

  Future<void> save() async {
    if (busy || widget.model == null) return;
    final values = fields.map((f) {
      final v = f.text.trim();
      if (v.isEmpty) return 0;
      if (!RegExp(r'^\d{1,5}(\.\d{1,2})?$').hasMatch(v)) return -1;
      return (double.parse(v) * 100).round();
    }).toList();
    setState(() => busy = true);
    try {
      if (fields[2].text.trim().isEmpty || fields[3].text.trim().isEmpty) {
        throw const FormatException();
      }
      if (!mounted ||
          await widget.connection.repo.diaryOwner() !=
              widget.connection.owner ||
          !mounted) {
        return;
      }
      await budget.configure(
        widget.model!,
        values[0],
        values[1],
        values[2],
        values[3],
        supplement: values[4],
      );
      if (!mounted) return;
      fields[4].clear();
      note = '已保存月度预算';
      data = budget.read();
    } catch (_) {
      note = '请核对限额、提醒和两项单价，最多两位小数，单项不超过一万元。';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: data,
    builder: (context, snapshot) {
      if (snapshot.hasError) return const Text('无法核对预算，暂停发送');
      if (!snapshot.hasData) return const LinearProgressIndicator();
      final d = snapshot.requireData;
      final p = d['policy'];
      final month = MonthlyBudget.month(DateTime.now());
      final b = d[month] as BudgetData?;
      String yuan(int cents) => (cents / 100).toStringAsFixed(2);
      return ExpansionTile(
        title: const Text('月度预算与提醒'),
        subtitle: Text(
          p == null
              ? '未设置限额'
              : '每月 ¥${yuan(p["limit"])} · ${_modelLabel(p['model'])}',
        ),
        children: [
          Text(
            '$month · 已计 ${MonthlyBudget.amount(b?["spent"] ?? 0)} · 在途或中断 ${MonthlyBudget.amount(b == null ? 0 : MonthlyBudget.held(b))}',
          ),
          if (b != null && MonthlyBudget.uncertain(b))
            const Text('有费用未知，暂停自动调用。请核对账单，按需补记差额。'),
          if (p != null)
            Text(
              '提醒 ¥${yuan(p["alert"])} · 每百万 Token 输入 ¥${yuan(p["input"])}，输出 ¥${yuan(p["output"])}',
            ),
          const Text(
            '仅限制本机本人由秧秧发起的调用。按本地自然月重算，设置沿用。请按服务商报价填写，和下方试算独立。输入按正文 UTF-8 字节数加 64 估计，输出按上限 1024（测试 128）预留。按回执 Token 结算，缺失保留预留。估算可能偏低，以账单为准。',
          ),
          if (widget.model == null)
            const Text('请先保存模型')
          else ...[
            Text('为 ${widget.model} 设置（元）'),
            for (var i = 0; i < fields.length; i++)
              TextField(
                key: ValueKey('monthly-$i'),
                controller: fields[i],
                enabled: !busy,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: InputDecoration(
                  labelText: const [
                    '每月限额',
                    '达到时提醒（留空关闭）',
                    '每百万输入 Token 单价',
                    '每百万输出 Token 单价',
                    '补记本月差额（只增加，选填）',
                  ][i],
                ),
              ),
            FilledButton(
              onPressed: busy ? null : save,
              child: const Text('保存月度预算'),
            ),
            Text(note),
          ],
        ],
      );
    },
  );
}

// Works even while usage is loading or the current request is awaiting consent.
class ExternalControls extends StatefulWidget {
  const ExternalControls(this.stop, {super.key});
  final void Function(bool remove) stop;
  @override
  State<ExternalControls> createState() => _ExternalControlsState();
}

class _ExternalControlsState extends State<ExternalControls> {
  bool removing = false;
  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (removing) const Text('删除本账号在本机保存的密钥？已发请求可能计费。删除不会吊销服务商密钥。'),
      Wrap(
        alignment: WrapAlignment.center,
        children: [
          TextButton(
            onPressed: removing
                ? () => setState(() => removing = false)
                : () => widget.stop(false),
            child: Text(removing ? '保留密钥' : '关闭外部 AI'),
          ),
          TextButton(
            onPressed: removing
                ? () => widget.stop(true)
                : () => setState(() => removing = true),
            child: Text(removing ? '确认删除' : '清除密钥'),
          ),
        ],
      ),
    ],
  );
}

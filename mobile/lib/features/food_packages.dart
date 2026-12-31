part of 'feeding.dart';

class _Packages extends StatefulWidget {
  const _Packages(this.page);
  final _FeedingState page;
  @override
  State<_Packages> createState() => _PackagesState();
}

class _PackagesState extends State<_Packages>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;
  static const labels = [
    '包装编号（每罐唯一）',
    '产品名',
    '销售地区',
    '段位（或不分段）',
    '配方版本',
    '批号',
    '包装凭据（标签原文和位置）',
    '开封日 YYYY-MM-DD',
    '冲调时间 YYYY-MM-DD HH:mm',
    '实际用量',
    '实际加水（毫升）',
  ];
  final fields = [for (final _ in labels) TextEditingController()];
  String unit = '克', message = '';
  String? selected;
  FoodBook? book;
  bool pending = false;
  @override
  void dispose() {
    for (final c in fields) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> load({bool save = false}) async {
    final page = widget.page;
    if (pending || !page.live || page.denied || page.history == null) return;
    setState(() {
      pending = true;
      message = '';
    });
    try {
      final result = await page.widget.repo.foodBook(
        page.widget.target,
        page.revision,
        entry: !save
            ? null
            : selected == null
            ? [for (final c in fields.take(8)) c.text]
            : [
                selected!,
                fields[8].text,
                fields[9].text,
                unit,
                fields[10].text,
              ],
      );
      if (!mounted || !page.live) return;
      book = result;
      if (save) {
        for (final c in selected == null ? fields.take(8) : fields.skip(8)) {
          c.clear();
        }
        message = selected == null ? '已登记包装' : '已留存冲调，未计摄入';
        selected = null;
        unit = '克';
      }
    } on FormatException catch (e) {
      message = e.message;
    } catch (_) {
      book = null;
      message = '未确认，请联网重读后核对，原样重试不会重复登记';
    } finally {
      if (mounted) {
        setState(() {
          pending = false;
        });
      }
    }
  }

  Widget field(int i) => TextField(
    controller: fields[i],
    enabled: !pending,
    autocorrect: false,
    enableSuggestions: false,
    decoration: InputDecoration(labelText: labels[i]),
  );
  void choose(String? id) => setState(() {
    selected = id;
    message = '';
    unit = '克';
    for (final c in fields.skip(8)) {
      c.clear();
    }
  });
  @override
  Widget build(BuildContext context) {
    super.build(context);
    return ExpansionTile(
      maintainState: true,
      title: const Text('奶粉与食品版本'),
      subtitle: const Text('本人本机 · 同批每罐单独登记'),
      onExpansionChanged: (open) {
        if (open) load();
      },
      children: [
        const Text('按包装照录，冲突先核对。不按评价建议替换，不推算冲调比例。实际摄入另记，不扣库存。'),
        if (book != null) ...[
          if (selected == null) ...[
            for (int i = 0; i < 8; i++) field(i),
            FilledButton(
              onPressed: pending ? null : () => load(save: true),
              child: const Text('登记开封'),
            ),
            if (message.isNotEmpty) Text(message),
          ],
          for (final r in book!.rows.where(
            (v) => v.length == 8 && (selected == null || v.first == selected),
          )) ...[
            const Divider(),
            Text(
              '${r.first} · ${r[1]} · ${r[2]} · ${r[3]} · ${r[4]} · 批号 ${r[5]}',
            ),
            Text('开封 ${r.last}'),
            ExpansionTile(
              key: ValueKey(r.first),
              title: Text('查看 ${r.first} 包装凭据'),
              children: [Text(r[6])],
            ),
            for (final m in book!.rows.where(
              (m) => m.length == 5 && m.first == r.first,
            ))
              Text('${m.first} · ${m[1]} · ${m[2]}${m[3]} · 加水 ${m[4]}毫升'),
            if (selected == null)
              OutlinedButton(
                onPressed: pending ? null : () => choose(r.first),
                child: Text('记录 ${r.first} 冲调'),
              ),
          ],
          if (selected != null) ...[
            field(8),
            field(9),
            Wrap(
              children: [
                for (final u in ['克', '平勺'])
                  ChoiceChip(
                    label: Text(u),
                    selected: unit == u,
                    onSelected: pending
                        ? null
                        : (_) => setState(() => unit = u),
                  ),
              ],
            ),
            field(10),
            FilledButton(
              onPressed: pending ? null : () => load(save: true),
              child: Text('保存 ${selected!} 冲调'),
            ),
            TextButton(
              onPressed: pending ? null : () => choose(null),
              child: const Text('放弃本次冲调'),
            ),
          ],
        ],
        if (pending) const Text('正在核对权限'),
        if ((selected != null || book == null) && message.isNotEmpty)
          Text(message),
        if (book == null && !pending)
          TextButton(onPressed: load, child: const Text('重新读取包装')),
      ],
    );
  }
}

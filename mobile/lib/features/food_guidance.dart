import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'identity/data/identity_repository.dart';

final _checked = DateTime.utc(2026, 12, 30, 19, 25);
final _expires = DateTime.utc(2027, 1, 31);
const _pregnancy = '孕期';
const _baby = '宝宝辅食';
const _sources = {
  _pregnancy: '原页复核 2026-06-15\nhttps://www.nhs.uk/pregnancy/keeping-well/foods-to-avoid/',
  _baby: '原页复核 2026-02-18\nhttps://www.nhs.uk/baby/weaning-and-feeding/foods-to-avoid-giving-babies-and-young-children/',
};

String? lookupFood(String stage, String query, DateTime now) {
  final source = _sources[stage];
  if (source == null || now.isBefore(_checked) || !now.isBefore(_expires)) {
    return null;
  }
  final name = query.trim();
  final advice = switch ((stage, name)) {
    (_pregnancy, '鲨鱼' || '剑鱼' || '马林鱼') => 'NHS 将这种鱼列为孕妇应避免食用的鱼类。',
    (_baby, '鲨鱼' || '剑鱼' || '马林鱼') => '宝宝及未满 16 岁的儿童应避免食用。鱼中的汞可能影响宝宝神经系统发育。',
    (_baby, '蜂蜜') => '宝宝超过 1 岁前不要喂蜂蜜，以免发生婴儿肉毒中毒。4 岁及以下也应避免含糖食品和饮料，包括蜂蜜中的天然糖。',
    _ => null,
  };
  if (advice == null) return null;
  return '$stage · $name\n$advice\n\n英国 NHS · $source\n本版核查 2026-12-31 03:25 UTC+8 · 2027-01-31 00:00 UTC 起停显';
}

class FoodGuidance extends StatefulWidget {
  const FoodGuidance({super.key, this.clock});
  final DateTime Function()? clock;
  @override
  State<FoodGuidance> createState() => _FoodGuidanceState();
}

class _FoodGuidanceState extends State<FoodGuidance>
    with WidgetsBindingObserver {
  final signals = Listenable.merge([
    IdentityRepository.sessionRevision,
    IdentityRepository.receiptScope,
  ]);
  String? stage;
  final field = TextEditingController();
  bool searched = false;
  Timer? timer;
  DateTime get now => (widget.clock ?? DateTime.now)();
  @override
  void initState() {
    super.initState();
    signals.addListener(reset);
    WidgetsBinding.instance.addObserver(this);
  }

  void search() {
    FocusScope.of(context).unfocus();
    timer?.cancel();
    final remaining = _expires.difference(now);
    if (remaining > Duration.zero && !now.isBefore(_checked)) {
      timer = Timer(remaining, () => setState(() {}));
    }
    setState(() => searched = true);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) reset();
  }

  void reset() {
    timer?.cancel();
    stage = null;
    field.clear();
    setState(() => searched = false);
  }

  @override
  void dispose() {
    signals.removeListener(reset);
    WidgetsBinding.instance.removeObserver(this);
    timer?.cancel();
    field.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('能不能吃')),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text('先选阶段，再输入食材全名。仅在本机查询，供核对一般资料。'),
        Wrap(
          spacing: 12,
          children: [
            for (final s in _sources.keys)
              ChoiceChip(
                label: Text(s),
                selected: stage == s,
                onSelected: (_) => setState(() {
                  stage = s;
                  searched = false;
                }),
              ),
          ],
        ),
        if (stage != null) ...[
          TextField(
            controller: field,
            enableSuggestions: false,
            autocorrect: false,
            enableIMEPersonalizedLearning: false,
            decoration: const InputDecoration(
              labelText: '食材名称',
              hintText: '例如鲨鱼、剑鱼、马林鱼、蜂蜜',
            ),
            onChanged: (_) => setState(() => searched = false),
            onSubmitted: (_) => search(),
          ),
          FilledButton(onPressed: search, child: const Text('查资料')),
          if (searched)
            SelectableText(lookupFood(stage!, field.text, now) ?? '暂时没有可核对的资料'),
        ],
      ],
    ),
  );
}

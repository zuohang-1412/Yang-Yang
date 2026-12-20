import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

// 示例只存在于本路由，不引用账号、存储或业务服务。
class DemoScreen extends StatefulWidget {
  const DemoScreen({super.key});
  @override
  State<DemoScreen> createState() => _DemoScreenState();
}

class _DemoScreenState extends State<DemoScreen> {
  static const pages = [
    ('档案', '小芽 · 4 岁，喜欢画画', '爸爸阿远和妈妈小禾', '第一次独立骑车'),
    ('相册', '🌱  阳台上的第一片新叶', '🌻  周末去看向日葵', '🌈  雨后的彩虹'),
    ('账本', '绘本 · 支出 28 元', '花种 · 支出 5 元', '彩笔 · 支出 12 元'),
  ];
  int selected = 0;
  final added = <int>{};
  @override
  Widget build(BuildContext context) {
    final page = pages[selected];
    return Scaffold(
      appBar: AppBar(title: const Text('向阳小家 · 示例')),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('你正以小禾的身份试用。所有内容均为虚构，退出即清空，不会保存到本人空间。'),
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                children: [
                  for (var i = 0; i < pages.length; i++)
                    ChoiceChip(
                      label: Text(pages[i].$1),
                      selected: selected == i,
                      onSelected: (_) => setState(() => selected = i),
                    ),
                ],
              ),
              Card(
                child: Column(
                  children: [
                    ListTile(title: Text(page.$2)),
                    ListTile(title: Text(page.$3)),
                    if (added.contains(selected))
                      ListTile(
                        title: Text(page.$4),
                        subtitle: const Text('刚刚添加 · 仅本次试用'),
                      ),
                  ],
                ),
              ),
              OutlinedButton(
                onPressed: () => setState(() {
                  if (!added.add(selected)) added.remove(selected);
                }),
                child: Text(added.contains(selected) ? '撤销添加' : '试着添加一条'),
              ),
              const SizedBox(height: 24),
              FilledButton(
                onPressed: () => context.go('/account'),
                child: const Text('回到本人空间'),
              ),
              TextButton(
                onPressed: () => context.go('/'),
                child: const Text('退出试用'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

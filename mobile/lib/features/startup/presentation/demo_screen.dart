import 'package:yangyang/app/design.dart';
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
    ('相册', '阳台上的第一片新叶', '周末去看向日葵', '雨后的彩虹'),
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
              const Landscape(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    CircleAvatar(
                      radius: 28,
                      backgroundImage: AssetImage('assets/he.png'),
                    ),
                    SizedBox(height: 14),
                    Text('向阳小家', style: Leaf.title),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              const Text(
                '你正以小禾的身份试用。所有内容均为虚构，退出即清空，不会保存到本人空间。',
                style: Leaf.caption,
              ),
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
              const SizedBox(height: 12),
              Card(
                child: Column(
                  children: [
                    ListTile(
                      leading: Mark(
                        [
                          Icons.face_rounded,
                          Icons.yard_outlined,
                          Icons.menu_book_rounded,
                        ][selected],
                      ),
                      title: Text(page.$2),
                    ),
                    ListTile(
                      leading: Mark(
                        [
                          Icons.people_outline_rounded,
                          Icons.wb_sunny_outlined,
                          Icons.local_florist_outlined,
                        ][selected],
                        tint: Leaf.cream,
                        tone: Leaf.ochre,
                      ),
                      title: Text(page.$3),
                    ),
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
                onPressed: () => context.pop(),
                child: const Text('回到本人空间'),
              ),
              TextButton(
                onPressed: () => context.pop(),
                child: const Text('退出试用'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

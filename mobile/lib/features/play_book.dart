import 'dart:convert';

const ages = ['1–2岁', '3–4岁', '5–6岁'];

class Idea {
  const Idea(this.name, this.age, this.material, this.tags, this.steps);
  final String name, material, steps;
  final int age;
  final List<String> tags;
  bool matches(String? a, String? m, String? t) =>
      (a == null || ages[age] == a) &&
      (m == null || material == m) &&
      (t == null || tags.contains(t));
}

const ideas = [
  Idea('洗手小鼓', 1, '徒手', ['生活自理', '律动'], '家长念「手心打小鼓，手背落小雨」，孩子跟着节拍模拟搓手，再交换领拍。'),
  Idea('袜子找朋友', 1, '袜子', ['颜色', '生活自理'], '混放两双不同颜色的袜子，按颜色配对，再试着自己穿上。'),
  Idea('小小回声', 0, '徒手', ['语言', '律动'], '家长拍一下手说「你好」，等孩子用动作或声音回应，再模仿孩子。'),
  Idea('窗边找色', 0, '徒手', ['颜色', '语言'], '指着屋内一件彩色物品说出颜色，一起找同色物品。'),
  Idea('半边太阳', 1, '纸笔', ['拼图', '颜色'], '大人画双色太阳，将纸分成两大片，孩子转动拼回，再说说颜色。'),
  Idea('车站拼图', 2, '纸笔', ['拼图', '数字'], '画三节编号车厢，大人分成三大片，打乱后请孩子按号接回。'),
  Idea('袜子商店', 2, '袜子', ['数字', '语言'], '轮流当店员和顾客，取走一双后说出还剩几只。'),
  Idea('影子问好', 2, '徒手', ['语言', '律动'], '一人变换手势，另一人模仿并为动作取名，再交换。'),
];

DateTime? playDate(String text) {
  if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(text)) return null;
  final day = DateTime.tryParse(text);
  return day != null && day.year > 0 && day.toString().split(' ').first == text
      ? day
      : null;
}

class PlayBook {
  final marks = <String>{};
  final rows = <String, Map<String, dynamic>>{};
  Iterable<Map<String, dynamic>> visible(Set<String> allowed) =>
      rows.values.where((r) => allowed.containsAll(r['who'] as List));
  void apply(
    String family,
    Map<String, dynamic> change, {
    bool restoring = false,
  }) {
    final name = change['mark'] ?? change['name'];
    if (!ideas.any((p) => p.name == name)) throw const FormatException();
    if (change.containsKey('mark')) {
      if (change['on'] is! bool || change.length != 2) {
        throw const FormatException();
      }
      if (change['on'] == true) {
        marks.add(name as String);
      } else {
        marks.remove(name);
      }
      return;
    }
    final id = change['id'], day = change['day'], who = change['who'];
    final date = playDate('$day');
    if (id is! String ||
        id.isEmpty ||
        day is! String ||
        date == null ||
        (!restoring && !rows.containsKey(id) && date.isAfter(DateTime.now())) ||
        who is! List ||
        who.isEmpty ||
        who.toSet().length != who.length ||
        who.any(
          (v) =>
              v is! String ||
              !v.startsWith('$family/') ||
              v.split('/').length != 3,
        ) ||
        (rows.containsKey(id) && jsonEncode(rows[id]) != jsonEncode(change))) {
      throw const FormatException();
    }
    rows[id] = change;
  }

  Map<String, dynamic> get data => {
    'marks': marks.toList(),
    'rows': rows.values.toList(),
  };
}

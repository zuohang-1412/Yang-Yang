class Stroller {
  Stroller(List<String> fields)
    : values = List<String>.unmodifiable(fields.map((s) => s.trim())) {
    if (values.length != 10 ||
        values.take(2).any((s) => s.isEmpty) ||
        values.any((s) => s.length > 120)) {
      throw const FormatException('请填写型号和规格，每项最多 120 个字符');
    }
    if (values[4].isNotEmpty &&
        (!RegExp(r'^[0-9]{1,3}(\.[0-9]{1,3})?$').hasMatch(values[4]) ||
            grams == 0)) {
      throw const FormatException('车重请填正数，整数和小数各最多三位');
    }
    if (values[9].isNotEmpty && !RegExp(r'^[0-9]{1,5}$').hasMatch(values[9])) {
      throw const FormatException('持有天数请填整天，最多五位');
    }
    if (values[5].isNotEmpty && !RegExp(r'^[0-9]{1,8}$').hasMatch(values[5])) {
      throw const FormatException('实际使用请填整分钟，最多八位');
    }
  }
  final List<String> values;
  int get grams {
    final parts = values[4].split('.');
    return int.parse(parts.first) * 1000 +
        (parts.length == 2 ? int.parse(parts.last.padRight(3, '0')) : 0);
  }

  String get weight => values[4].isEmpty
      ? '未记录'
      : '${(grams / 1000).toStringAsFixed(3).replaceFirst(RegExp(r'\.?0+$'), '')} kg';
  String get duration {
    final m = int.tryParse(values[5]);
    return m == null ? '未记录' : '${m ~/ 60} 小时 ${m % 60} 分';
  }

  String get title => '${values.first} · ${values[1]}';
  List<String> get comparison => [
    ...values.sublist(2, 4),
    weight,
    duration,
    ...values.sublist(6, 9),
    values[9].isEmpty ? '' : '${int.parse(values[9])} 天',
  ].map((s) => s.isEmpty ? '未记录' : s).toList();
  static List<Stroller> update(List<Stroller> rows, Stroller item, int? index) {
    for (final (i, row) in rows.indexed) {
      if (i != index &&
          row.values.first == item.values.first &&
          row.values[1] == item.values[1]) {
        throw const FormatException('该型号和规格已有记录，请编辑原记录');
      }
    }
    final next = [...rows];
    if (index == null) {
      next.add(item);
    } else {
      next[index] = item;
    }
    return next;
  }
}

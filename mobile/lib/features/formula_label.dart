class FormulaLabel {
  FormulaLabel(List<String> fields) : this._(fields, false);
  FormulaLabel._(List<String> fields, this.checked)
    : values = List.unmodifiable(fields.map((v) => v.trim())) {
    if (values.length != 7 ||
        values.every((v) => v.isEmpty) ||
        values.any((v) => v.length > 240)) {
      throw const FormatException('请至少填写一项，每项最多 240 个字符');
    }
    if (checked && !complete) throw const FormatException('草稿不能确认');
  }
  final List<String> values;
  final bool checked;
  bool get complete =>
      values.take(6).every((v) => v.isNotEmpty) && values.last.isEmpty;
  String get status => values.last.isNotEmpty
      ? '草稿 · 资料冲突'
      : !complete
      ? '草稿 · 缺资料'
      : checked
      ? '本人已核对'
      : '待核对';
  String get title =>
      values.take(4).map((v) => v.isEmpty ? '待补' : v).join(' · ');
  FormulaLabel edit(List<String> fields) => FormulaLabel(fields);
  FormulaLabel confirm() => FormulaLabel._(values, true);
  Map<String, Object> encode() => {'values': values, 'checked': checked};
  factory FormulaLabel.decode(Map<String, dynamic> map) =>
      FormulaLabel._(List<String>.from(map['values']), map['checked'] as bool);
  static List<FormulaLabel> update(
    List<FormulaLabel> rows,
    FormulaLabel item,
    int? index,
  ) {
    for (final (i, row) in rows.indexed) {
      if (i != index &&
          item.values.take(4).indexed.every((e) => row.values[e.$1] == e.$2) &&
          (item.values.take(4).every((v) => v.isNotEmpty) ||
              item.values.indexed.every((e) => row.values[e.$1] == e.$2))) {
        throw const FormatException('已有相同记录，请编辑原卡并注明冲突');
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

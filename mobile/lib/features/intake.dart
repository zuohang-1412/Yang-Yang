String codeKey(String code) =>
    RegExp(r'^\d{12}$').hasMatch(code) ? '0$code' : code;

(String, int, int, String)? parsePack(String text) {
  final match = RegExp(
    r'^(.+?[^0-9零〇一二两三四五六七八九十百千万半点几多.\-]|[^0-9零〇一二两三四五六七八九十百千万半点几多.\-])([0-9一二两三四五六七八九十]+)(?:提|箱|组|袋)(?:各|每提|每箱|[xX×*])([0-9一二两三四五六七八九十]+)(包|盒|瓶|卷|片|件|袋|支|个|罐|张|本|双|只|条|块|板|枚|套)[。.!！]?$',
  ).firstMatch(text.trim().replaceAll(RegExp(r'\s+'), ''));
  if (match == null) return null;
  int number(String s) {
    if (RegExp(r'^[1-9]\d{0,7}$').hasMatch(s)) return int.parse(s);
    if (!RegExp(r'^(?:[一二两三四五六七八九]|[二三四五六七八九]?十[一二三四五六七八九]?)$').hasMatch(s)) {
      return 0;
    }
    int digit(String v) => '零一二三四五六七八九'.indexOf(v.replaceAll('两', '二'));
    final parts = s.split('十');
    return parts.length == 1
        ? digit(s)
        : (parts.first.isEmpty ? 1 : digit(parts.first)) * 10 +
              (parts.last.isEmpty ? 0 : digit(parts.last));
  }

  final n = number(match[2]!), m = number(match[3]!);
  if (n <= 0 || m <= 0 || n > 99999999 ~/ m) return null;
  return (match[1]!, n, m, match[4]!);
}

class StockEntry {
  const StockEntry(
    this.id,
    this.name,
    this.spec,
    this.location,
    this.count,
    this.each,
    this.unit,
    this.code, {
    this.approved = false,
  });
  final String id, name, spec, location, unit, code;
  final int count, each;
  final bool approved;
  int get total => count * each;
  String get label => '$name（$spec）';
  bool get valid =>
      [
        id,
        name,
        spec,
        location,
        unit,
      ].every((s) => s.trim().isNotEmpty && s.length <= 80) &&
      code.length <= 128 &&
      count > 0 &&
      each > 0 &&
      count <= 99999999 ~/ each;
  StockEntry approve() => StockEntry(
    id,
    name,
    spec,
    location,
    count,
    each,
    unit,
    code,
    approved: true,
  );
}

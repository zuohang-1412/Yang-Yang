import 'dart:convert';

int _cents(String raw) {
  if (!RegExp(r'^(0|[1-9]\d{0,6})(\.\d{1,2})?$').hasMatch(raw)) {
    throw const FormatException();
  }
  final parts = raw.split('.');
  final n =
      int.parse(parts.first) * 100 +
      (parts.length == 2 ? int.parse(parts.last.padRight(2, '0')) : 0);
  if (n <= 0) throw const FormatException();
  return n;
}

String moneyText(int cents) =>
    '${cents ~/ 100}.${(cents % 100).toString().padLeft(2, '0')}';

class Offer {
  static const sources = ['商品链接', '图文经验', '手记'];
  final String kind, note, name, model, size;
  final int quantity, price;
  final int? target, pending;
  final bool repeat, alert;
  Offer._(
    this.kind,
    this.note,
    this.name,
    this.model,
    this.size,
    this.quantity,
    this.price,
    this.target,
    this.repeat,
    this.alert,
    this.pending,
  );
  factory Offer.parse(List<String> fields, {bool repeat = false}) {
    final [kind, note, name, model, size, count, price, target] = fields
        .map((e) => e.trim())
        .toList();
    if (!sources.contains(kind) ||
        note.isEmpty ||
        note.length > 500 ||
        [name, model, size].any(
          (e) =>
              e.isEmpty ||
              e.length > 32 ||
              e.contains(RegExp(r'[\x00-\x1f\x7f]|://')),
        ) ||
        !RegExp(r'^[1-9]\d{0,3}$').hasMatch(count)) {
      throw const FormatException();
    }
    if (kind == sources.first) {
      final u = Uri.tryParse(note);
      if (u == null ||
          u.scheme != 'https' ||
          u.host.isEmpty ||
          u.userInfo.isNotEmpty ||
          note.contains(RegExp(r'\s'))) {
        throw const FormatException();
      }
    }
    return Offer._(
      kind,
      note,
      name,
      model,
      size,
      int.parse(count),
      _cents(price),
      target.isEmpty ? null : _cents(target),
      repeat,
      false,
      null,
    );
  }
  factory Offer.restore(List data) => Offer.parse(
    data.take(8).cast<String>().toList(),
    repeat: data[8] as bool,
  )._copy(data[9] as int?, data[8] as bool);
  List<String> get fields => [
    kind,
    note,
    name,
    model,
    size,
    '$quantity',
    moneyText(price),
    target == null ? '' : moneyText(target!),
  ];
  List<Object?> get data => [...fields, repeat, pending];
  (String, String, String, int) get spec => (name, model, size, quantity);
  String get unit {
    final rounded = (price * 2 + quantity) ~/ (2 * quantity);
    return rounded == 0 ? '<0.01' : moneyText(rounded);
  }

  String get summary =>
      '$name · $model · $size · $quantity 件装\n整包 ${moneyText(price)} 元 · 单价 $unit 元/件';
  Offer _copy(int? value, bool keep) => Offer._(
    kind,
    note,
    name,
    model,
    size,
    quantity,
    price,
    target,
    keep,
    false,
    value,
  );
  Offer mark({bool ack = false}) =>
      _copy(ack ? null : pending, ack ? repeat : !repeat);
  String get payload => jsonEncode([name, model, size, quantity, price]);
  Offer quote(String value) {
    final next = _cents(value.trim());
    return Offer._(
      kind,
      note,
      name,
      model,
      size,
      quantity,
      next,
      target,
      repeat,
      target != null && price > target! && next <= target!,
      target != null && price > target! && next <= target! ? next : pending,
    );
  }
}

String readOffer(String raw) {
  if (jsonDecode(raw) case [
    String name,
    String model,
    String size,
    int quantity,
    int price,
  ]) {
    if (price > 0 && price <= 999999999) {
      final item = Offer.parse([
        '手记',
        '共享',
        name,
        model,
        size,
        '$quantity',
        moneyText(price),
        '',
      ]);
      if (raw == item.payload) return item.summary;
    }
  }
  throw const FormatException();
}

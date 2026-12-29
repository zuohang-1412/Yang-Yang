import 'dart:convert';

int ledgerMonth(DateTime day, int start) {
  final last = DateTime.utc(day.year, day.month + 1, 0).day;
  final month = DateTime.utc(
    day.year,
    day.month - (day.day < start.clamp(1, last) ? 1 : 0),
  );
  return month.year * 100 + month.month;
}

DateTime ledgerDate(int n) => DateTime.utc(n ~/ 10000, n ~/ 100 % 100, n % 100);
int dayNumber(DateTime d) => d.year * 10000 + d.month * 100 + d.day;

class Posting {
  Posting(
    this.id,
    this.book,
    this.account,
    this.kind,
    this.cents,
    this.date,
    this.fields,
    this.to, {
    this.private = true,
  });
  final bool private;
  final String id, book, account, kind, to;
  final int cents, date;
  final List<String> fields;
  List<Object> toJson() => [
    id,
    book,
    account,
    kind,
    cents,
    date,
    fields,
    to,
    private,
  ];
  factory Posting.read(List<dynamic> a) => Posting(
    a[0],
    a[1],
    a[2],
    a[3],
    a[4],
    a[5],
    List<String>.from(a[6]),
    a[7],
    private: a[8],
  );
}

int total(Iterable<Posting> rows, String kind) =>
    rows.where((r) => r.kind == kind).fold<int>(0, (s, r) => s + r.cents);

class Ledger {
  final _rows = <String, Posting>{};
  Ledger([String? raw]) {
    if (raw != null) {
      for (final a in jsonDecode(raw) as List) {
        post(Posting.read(a));
      }
    }
  }
  String encode() => jsonEncode(_rows.values.toList());
  final _privacy = <(String, String), bool>{};
  final _balances = <(String, String), int>{};
  Iterable<String> visibleBooks(bool family) => _privacy.entries
      .where((e) => !family || !e.value)
      .map((e) => e.key.$1)
      .toSet();
  Set<String> get books => _rows.values.map((r) => r.book).toSet();
  bool? hidden(String book, String account) => _privacy[(book, account)];
  Set<String> accounts(String book, {bool family = false}) => _privacy.entries
      .where((e) => e.key.$1 == book && (!family || !e.value))
      .map((e) => e.key.$2)
      .toSet();
  int balance(String book, String account) => _balances[(book, account)] ?? 0;

  void post(Posting r) {
    final old = _rows[r.id];
    if (old != null) {
      if (jsonEncode(old) != jsonEncode(r)) {
        throw StateError('操作编号冲突');
      }
      return;
    }
    if ((hidden(r.book, r.account) ?? r.private) != r.private ||
        (r.to.isNotEmpty && hidden(r.book, r.to) != r.private)) {
      throw StateError('账户范围固定，转账须在同一范围内');
    }
    if (r.book.trim().isEmpty ||
        r.account.trim().isEmpty ||
        r.id.isEmpty ||
        r.cents <= 0 ||
        r.cents > 9999999999 ||
        r.fields.length != 4 ||
        r.date < 19000101 ||
        r.date > 99991231 ||
        dayNumber(ledgerDate(r.date)) != r.date ||
        !['收入', '支出', '转账'].contains(r.kind) ||
        (r.kind == '转账'
            ? (r.account == r.to ||
                  hidden(r.book, r.account) == null ||
                  hidden(r.book, r.to) == null)
            : r.to.isNotEmpty)) {
      throw StateError('请核对日期、金额和同一本账中的两个不同账户');
    }
    final from = (r.book, r.account);
    _privacy[from] = r.private;
    _balances[from] =
        balance(r.book, r.account) + (r.kind == '收入' ? r.cents : -r.cents);
    if (r.kind == '转账') {
      _balances[(r.book, r.to)] = balance(r.book, r.to) + r.cents;
    }
    _rows[r.id] = r;
  }

  Iterable<Posting> find(
    String book,
    String account,
    int? month,
    int start,
    List<String> fields, {
    bool family = false,
  }) => _rows.values.where(
    (r) =>
        (!family || !r.private) &&
        r.book == book &&
        (account.isEmpty || account == r.account || account == r.to) &&
        (month == null || ledgerMonth(ledgerDate(r.date), start) == month) &&
        fields.asMap().entries.every(
          (e) => e.value.isEmpty || r.fields[e.key] == e.value,
        ),
  );
}

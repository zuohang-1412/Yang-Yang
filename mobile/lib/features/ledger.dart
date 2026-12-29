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
  factory Posting.read(List<dynamic> a) => a.length == 10
      ? PlanOrder(a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7], a[8], a[9])
      : Posting(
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

class PlanOrder extends Posting {
  PlanOrder(
    String id,
    String book,
    String account,
    String kind,
    int cents,
    int date,
    this.count,
    this.target,
    this.link,
    this.revision,
  ) : super(id, book, account, kind, cents, date, const ['', '', '', ''], '');
  final int count, revision;
  final String target, link;
  @override
  List<Object> toJson() => [
    id,
    book,
    account,
    kind,
    cents,
    date,
    count,
    target,
    link,
    revision,
  ];
}

class Due {
  Due(this.series, this.index, this.date, this.cents);
  final PlanOrder series;
  final int index, date;
  int cents;
  String? paid;
  bool cancelled = false;
  bool get open => paid == null && !cancelled;
  String get kind => series.kind == '周期收入' ? '收入' : '支出';
  String get id => '${series.id}/$index';
  bool matches(String b, String a) => series.book == b && series.account == a;
}

class Ledger {
  final _events = <String, Posting>{};
  final dues = <String, Due>{};
  final _used = <String>{};
  final limits = <(String, String, int), int>{};
  final _warned = <(String, String, int)>{};
  final alerts = <(String, String, int)>{};

  PlanOrder order(
    String id,
    String action,
    String b,
    String a,
    int date,
    int cents,
    int count, [
    String target = '',
    String link = '',
  ]) => PlanOrder(
    id,
    b,
    a,
    action,
    cents,
    date,
    count,
    target,
    link,
    _events.length,
  );
  Iterable<Posting> candidates(Due d) => find(
    d.series.book,
    d.series.account,
    null,
    1,
    [],
  ).where((r) => r.kind == d.kind && !_used.contains(r.id));
  Posting? receipt(Due d) => _rows[d.paid];
  int forecast(String b, String a, int end) {
    int value = 0;
    for (final r in find(b, a, null, 1, [])) {
      if (r.date <= end) {
        value += r.kind == '收入' || r.to == a ? r.cents : -r.cents;
      }
    }
    for (final d in dues.values) {
      if (d.open && d.matches(b, a) && d.date <= end) {
        value += d.kind == '收入' ? d.cents : -d.cents;
      }
    }
    return value;
  }

  (int, int) budget(String b, String a, int month) {
    final spent = total(find(b, a, month, 1, []), '支出');
    final reserved = dues.values
        .where(
          (d) =>
              d.matches(b, a) &&
              d.open &&
              d.date ~/ 100 == month &&
              d.kind == '支出',
        )
        .fold<int>(0, (s, d) => s + d.cents);
    return (spent, reserved);
  }

  void _warn() {
    for (final k in limits.keys) {
      if (_warned.contains(k)) continue;
      final (spent, reserved) = budget(k.$1, k.$2, k.$3);
      if (spent + reserved >= limits[k]!) {
        _warned.add(k);
        alerts.add(k);
      }
    }
  }

  void _apply(PlanOrder r) {
    if (r.revision != _events.length) throw StateError('账本已变化，请刷新核对');
    final privacy = hidden(r.book, r.account);
    if (privacy == null || r.id.isEmpty) throw StateError('请选择已有账户');
    if (r.date < 0 || r.date > 99991231) {
      throw StateError('请核对日期');
    }
    final date = ledgerDate(r.date);
    final valid =
        r.date >= 19000101 && r.date <= 99991231 && dayNumber(date) == r.date;
    if (r.kind == '知道了' &&
        valid &&
        alerts.remove((r.book, r.account, r.date ~/ 100))) {
      return;
    }
    if (!['取消计划', '关联', '取消本次'].contains(r.kind) &&
        (r.cents <= 0 || r.cents > 9999999999)) {
      throw StateError('请核对金额');
    }
    if (r.kind == '月预算' && valid) {
      limits[(r.book, r.account, r.date ~/ 100)] = r.cents;
      return;
    }
    if (['周期收入', '周期支出', '分期'].contains(r.kind)) {
      final split = r.kind == '分期';
      if (!valid ||
          r.count < 1 ||
          r.count > 120 ||
          split && r.cents < r.count ||
          DateTime.utc(date.year, date.month + r.count, 0).year > 9999) {
        throw StateError('请核对日期、期数和金额');
      }
      final each = split ? r.cents ~/ r.count : r.cents;
      for (int i = 0; i < r.count; i++) {
        final last = DateTime.utc(date.year, date.month + i + 1, 0);
        final d = Due(
          r,
          i,
          dayNumber(
            DateTime.utc(last.year, last.month, date.day.clamp(1, last.day)),
          ),
          each + (split && i == r.count - 1 ? r.cents % r.count : 0),
        );
        dues[d.id] = d;
      }
      return;
    }
    final d = dues[r.target];
    if (d == null || !d.matches(r.book, r.account) || !d.open) {
      throw StateError('账期已变化');
    }
    switch (r.kind) {
      case '本次':
        d.cents = r.cents;
      case '以后':
      case '取消计划':
        for (final other in dues.values) {
          if (other.series != d.series || !other.open) continue;
          if (r.kind == '取消计划') {
            other.cancelled = true;
          } else if (other.index > d.index) {
            other.cents = r.cents;
          }
        }
      case '取消本次':
        d.cancelled = true;
      case '关联':
        if (!candidates(d).any((p) => p.id == r.link)) {
          throw StateError('请重新核对流水');
        }
        d.paid = r.link;
        _used.add(r.link);
      case '实付':
        _cash(
          Posting(
            r.id,
            r.book,
            r.account,
            d.kind,
            r.cents,
            r.date,
            ['', '', '', '第${d.index + 1}期'],
            '',
            private: privacy,
          ),
        );
        d.paid = r.id;
        _used.add(r.id);
      default:
        throw StateError('请核对操作');
    }
  }

  final _rows = <String, Posting>{};
  Ledger([String? raw]) {
    if (raw != null) {
      for (final a in jsonDecode(raw) as List) {
        post(Posting.read(a));
      }
    }
  }
  String encode() => jsonEncode(_events.values.toList());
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
    final old = _events[r.id];
    if (old != null) {
      if (jsonEncode(old) != jsonEncode(r)) {
        throw StateError('操作编号冲突');
      }
      return;
    }
    if (r is PlanOrder) {
      _apply(r);
    } else {
      _cash(r);
    }
    _events[r.id] = r;
    _warn();
  }

  void _cash(Posting r) {
    if (_rows.containsKey(r.id) ||
        (hidden(r.book, r.account) ?? r.private) != r.private ||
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

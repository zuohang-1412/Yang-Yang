part of 'ledger.dart';

const loanKinds = ['垫付', '报销', '归还', '调减', '调增'];
Never _invalid() => throw StateError('请核对单号、币种、分配合计与剩余欠款');

int _units(String code, String raw) {
  final canonical = originalAmount(code, raw);
  if (canonical == null) _invalid();
  return int.parse(canonical.split(' ').last.replaceAll('.', ''));
}

String loanMoney(String code, int n) {
  final d = currencyDigits[code]!;
  final s = n.toString().padLeft(d + 1, '0');
  return d == 0
      ? s
      : '${s.substring(0, s.length - d)}.${s.substring(s.length - d)}';
}

Map<String, int> _split(String code, String raw, int total) {
  final result = <String, int>{};
  for (final pair in raw.split(RegExp('[,，]'))) {
    final a = pair.split(RegExp('[:：]'));
    final name = a.first.trim();
    if (a.length != 2 || name.isEmpty || result.containsKey(name)) _invalid();
    final n = _units(code, a.last.trim());
    if (n > total) _invalid();
    total -= n;
    result[name] = n;
  }
  if (total != 0) _invalid();
  return result;
}

typedef Parties = (String, String);

class Advance {
  Advance(this.entry);
  final Posting entry;
  String get code => entry.fields[1];
  final due = <Parties, int>{};
  final original = <Parties, int>{};
  final history = <Posting>[];
}

class LoanJournal {
  final items = <(String, bool, String), Advance>{};
  final _bills = <(String, bool, String), Posting>{};
  final _linked = <String>{};

  void apply(Posting r, Posting? source) {
    final f = r.fields;
    final opening = r.kind == '垫付';
    if (r.id.isEmpty ||
        r.cents != 0 ||
        f.length != (opening ? 7 : 6) ||
        f.any((s) => s.trim().isEmpty || s.trim() != s || s.length > 48) ||
        RegExp('[,，:：]').hasMatch(f.first)) {
      _invalid();
    }
    final bill = (r.book, r.private, f.first);
    final old = _bills[bill];
    if (old != null) {
      // A retry may have a fresh operation ID and a later local date.
      if (old.kind != r.kind ||
          old.account != r.account ||
          old.to != r.to ||
          jsonEncode(old.fields) != jsonEncode(f)) {
        throw StateError('单号已使用，请核对原记录');
      }
      return;
    }
    final code = f[1];
    final n = _units(code, f[opening ? 3 : 2]);
    if (opening) {
      if (source == null ||
          source.kind != '支出' ||
          source.book != r.book ||
          source.private != r.private ||
          source.account != r.account ||
          _linked.contains(source.id)) {
        _invalid();
      }
      final rate = f[2];
      if (!RegExp(r'^(0|[1-9]\d{0,7})(\.\d{1,8})?$').hasMatch(rate)) _invalid();
      final scale = BigInt.from(10).pow(currencyDigits[code]! + 8);
      final parts = rate.split('.');
      final price = BigInt.parse(
        parts.first + (parts.length == 2 ? parts.last : '').padRight(8, '0'),
      );
      if ((code == 'CNY' && price != BigInt.from(100000000)) ||
          (BigInt.from(n) * price * BigInt.from(100) + scale ~/ BigInt.two) ~/
                  scale !=
              BigInt.from(source.cents)) {
        throw StateError('折算金额须与原支出一致，人民币汇率为 1');
      }
      final net = _split(code, f[4], n);
      _split(code, f[5], n);
      _split(
        code,
        f[6],
        n,
      ).forEach((person, share) => net[person] = (net[person] ?? 0) - share);
      final a = Advance(r);
      // Match net obligations in payer order, without changing cash postings.
      for (final debtor in net.keys.where((p) => net[p]! < 0)) {
        for (final payer in net.keys.where((p) => net[p]! > 0)) {
          final amount = net[payer]!.clamp(0, -net[debtor]!);
          if (amount == 0) break;
          a.due[(debtor, payer)] = amount;
          net[debtor] = net[debtor]! + amount;
          net[payer] = net[payer]! - amount;
        }
      }
      if (a.due.isEmpty) throw StateError('没有待结垫款');
      a.original.addAll(a.due);
      items[bill] = a;
      _linked.add(source.id);
    } else {
      final pair = (f[3], f[4]);
      final updates = <Advance, int>{};
      for (final line in _split(code, f[5], n).entries) {
        final a = items[(r.book, r.private, line.key)];
        if (a == null ||
            a.entry.book != r.book ||
            a.entry.private != r.private ||
            a.code != code ||
            !a.due.containsKey(pair)) {
          _invalid();
        }
        final next = a.due[pair]! + (r.kind == '调增' ? line.value : -line.value);
        if (next < 0 || next > a.original[pair]!) _invalid();
        updates[a] = next;
      }
      updates.forEach((a, next) {
        a.due[pair] = next;
        a.history.add(r);
      });
    }
    _bills[bill] = r;
  }
}

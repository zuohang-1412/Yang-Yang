part of 'ledger.dart';

class CashReport {
  CashReport(this.rows, this.zero, this.account);
  final List<Posting> rows;
  final List<int> zero;
  final String account;
  String get csv {
    String quote(String s) {
      if (RegExp(r'^[\s\u0000-\u001f\ufeff]*[=+@－＋＠＝-]').hasMatch(s)) s = "'$s";
      return '"${s.replaceAll('"', '""')}"';
    }

    return '\ufeff日期,类型,金额分,人,项目,商户,标签,类别\r\n${rows.map((r) {
      final transfer = r.kind == '转账';
      return [
        r.date.toString(),
        transfer ? (r.account == account ? '转出' : '转入') : r.kind,
        r.cents.toString(),
        ...transfer ? List.filled(5, '') : [...r.fields.take(4), category(r)],
      ].map(quote).join(',');
    }).join('\r\n')}';
  }
}

extension Reports on Ledger {
  CashReport report(String b, String a, int start, int end) {
    if (start < 19000101 || end > 99991231 || start > end) {
      throw StateError("请核对日期范围");
    }
    final first = ledgerDate(start), last = ledgerDate(end);
    if (hidden(b, a) == null ||
        dayNumber(first) != start ||
        dayNumber(last) != end ||
        last.difference(first).inDays > 365) {
      throw StateError('请核对账户和日期，最多 366 天');
    }
    final rows =
        find(
            b,
            a,
            null,
            1,
            [],
          ).where((r) => r.date >= start && r.date <= end).toList()
          ..sort((x, y) => x.date.compareTo(y.date));
    final spent = rows.where((r) => r.kind == '支出').map((r) => r.date).toSet();
    final today = dayNumber(DateTime.now());
    return CashReport(rows, [
      for (var d = first; !d.isAfter(last); d = d.add(const Duration(days: 1)))
        if (dayNumber(d) < today && !spent.contains(dayNumber(d))) dayNumber(d),
    ], a);
  }

  bool editable(Posting r) =>
      !sales.containsKey(r.id) &&
      !_giftLinks.contains(r.id) &&
      r.kind != '转账' &&
      !_used.contains(r.id) &&
      !loans._linked.contains(r.id);
  Iterable<Posting> history(String b, String a) => _events.values.where(
    (e) => e.kind == '纠错' && e.book == b && e.account == a,
  );
  String get snapshot => sha256.convert(utf8.encode(encode())).toString();
  ({Posting order, Map<int, int> delta}) preview(
    String id,
    String b,
    String a,
    String actor,
    String reason,
    Map<String, int> changes,
  ) {
    final privacy = hidden(b, a);
    if (privacy == null ||
        actor.trim().isEmpty ||
        reason.trim().isEmpty ||
        changes.isEmpty ||
        id.isEmpty) {
      throw StateError('请选流水并填写原因');
    }
    final delta = <int, int>{}, income = <int, int>{};
    final audit = <String, List<int>>{};
    for (final e in changes.entries) {
      final r = _rows[e.key] ?? removed[e.key];
      final restoring = removed.containsKey(e.key);
      final n = e.value;
      if (r == null ||
          r.account != a ||
          r.book != b ||
          !editable(r) ||
          n < 0 ||
          n > 9999999999 ||
          (restoring ? n != r.cents : n == r.cents)) {
        throw StateError('流水只读、金额未变或不可恢复');
      }
      final old = restoring ? 0 : r.cents, m = r.date ~/ 100;
      audit[r.id] = [old, n, r.date];
      final diff = n - old;
      if (r.kind == '收入') income[m] = (income[m] ?? 0) + diff;
      delta[m] = (delta[m] ?? 0) + (r.kind == '收入' ? diff : -diff);
    }
    for (final e in income.entries) {
      if (unassigned((b, a, e.key)) + e.value < 0) {
        throw StateError('收入不足，请先释放 ${e.key} 已分配信封');
      }
    }
    return (
      order: Posting(
        id,
        b,
        a,
        '纠错',
        0,
        0,
        [actor, reason, snapshot, jsonEncode(audit)],
        '',
        private: privacy,
      ),
      delta: delta,
    );
  }

  void _correct(Posting order) {
    final f = order.fields;
    if (f[2] != snapshot) throw StateError('账本已变化，请重新预览');
    final audit = jsonDecode(f[3]) as Map;
    final p = preview(order.id, order.book, order.account, f[0], f[1], {
      for (final e in audit.entries) e.key as String: e.value[1] as int,
    });
    if (jsonEncode(p.order) != jsonEncode(order)) throw StateError('请重新核对原账');
    for (final id in audit.keys) {
      final r = _rows.remove(id) ?? removed.remove(id)!;
      final n = audit[id][1] as int;
      if (n == 0) {
        removed[r.id] = r;
      } else {
        _rows[r.id] = Posting(
          r.id,
          r.book,
          r.account,
          r.kind,
          n,
          r.date,
          r.fields,
          '',
          private: r.private,
        );
      }
    }
    final key = (order.book, order.account);
    // Reconcile against all live postings, including incoming transfers.
    _balances[key] = find(order.book, order.account, null, 1, []).fold<int>(
      0,
      (sum, row) =>
          sum +
          (row.kind == '收入' || row.to == order.account
              ? row.cents
              : -row.cents),
    );
  }
}

String category(Posting r) =>
    r.fields.length == 5 && r.fields.last.trim().isNotEmpty
    ? r.fields.last.trim()
    : '未分类';

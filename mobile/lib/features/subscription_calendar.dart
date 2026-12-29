import 'dart:math';

class Subscription {
  const Subscription(
    this.anchor,
    this.cents,
    this.months, {
    this.skipped,
    this.used,
    this.payments = const {},
  });
  final DateTime anchor;
  final int cents, months;
  final DateTime? skipped, used;
  final Map<String, List<int>> payments;
  int get average => (cents + months ~/ 2) ~/ months;
  bool idle(DateTime now) =>
      used != null &&
      DateTime.utc(now.year, now.month, now.day)
              .difference(DateTime.utc(used!.year, used!.month, used!.day))
              .inDays >=
          90;
  DateTime occurrence(int index) {
    final month = anchor.month + index * months;
    return DateTime(
      anchor.year,
      month,
      min(anchor.day, DateTime(anchor.year, month + 1, 0).day),
      9,
    );
  }

  DateTime? inMonth(DateTime month) {
    final offset = (month.year - anchor.year) * 12 + month.month - anchor.month;
    return offset < 0 || offset % months != 0
        ? null
        : occurrence(offset ~/ months);
  }

  DateTime due(DateTime now) {
    var index = max(
      0,
      ((now.year - anchor.year) * 12 + now.month - anchor.month) ~/ months,
    );
    var date = occurrence(index);
    while (!date.isAfter(now)) {
      date = occurrence(++index);
    }
    return date;
  }

  DateTime next(DateTime now) {
    final first = due(now);
    return first == skipped ? due(first) : first;
  }

  Subscription pause(DateTime now) => Subscription(
    anchor,
    cents,
    months,
    skipped: due(now),
    used: used,
    payments: payments,
  );
  Subscription resume() =>
      Subscription(anchor, cents, months, used: used, payments: payments);
  Subscription confirm(String id, int month, int amount) {
    final updated = Map.of(payments);
    if (amount == 0) {
      updated.remove(id);
    } else {
      updated[id] = [month, amount];
    }
    return Subscription(
      anchor,
      cents,
      months,
      skipped: skipped,
      used: used,
      payments: updated,
    );
  }

  int paid(int month) => payments.values
      .where((v) => v.first == month)
      .fold(0, (sum, v) => sum + v.last);
  Map<String, dynamic> toJson() => {
    'anchor': anchor.toIso8601String(),
    'cents': cents,
    'months': months,
    'skip': skipped?.toIso8601String(),
    'used': used?.toIso8601String(),
    'payments': payments,
  };
  factory Subscription.read(Map<String, dynamic> v) => Subscription(
    DateTime.parse(v['anchor']),
    v['cents'],
    v['months'],
    skipped: DateTime.tryParse(v['skip'] ?? ''),
    used: DateTime.tryParse(v['used'] ?? ''),
    payments: (v['payments'] as Map<String, dynamic>).map(
      (k, x) => MapEntry(k, List<int>.from(x)),
    ),
  );
}

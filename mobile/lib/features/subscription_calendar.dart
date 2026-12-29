import 'dart:math';

class Subscription {
  const Subscription(
    this.anchor,
    this.cents,
    this.months, {
    this.skipped,
    this.used,
    this.payments = const {},
    this.account = '',
    this.periods = const {},
    this.originals = const {},
  });
  final String account;
  final Map<String, int> periods;
  final Map<String, String> originals;
  int periodOf(String id) => periods[id] ?? payments[id]!.first;
  bool taken(int period) => payments.keys.any((id) => periodOf(id) == period);
  String reference(String service) =>
      account.isEmpty ? service : '$service#$account';
  int billingMonth(String service, String label, int paidMonth) {
    final prefix = reference(service);
    if (label == prefix) return paidMonth;
    if (service.contains('#') || !label.startsWith('$prefix##')) return 0;
    final suffix = label.substring(prefix.length + 2);
    return RegExp(r'^[1-9][0-9]{5}$').hasMatch(suffix) ? int.parse(suffix) : 0;
  }

  bool conflicts(String service, String label, int month, String operation) =>
      payments.containsKey(operation) ||
      billingMonth(service, label, month) != 0;

  bool matches(String service, String label, int paidMonth) {
    return aligned(billingMonth(service, label, paidMonth));
  }

  bool aligned(int period) {
    final delta =
        (period ~/ 100 - anchor.year) * 12 + period % 100 - anchor.month;
    return period >= 100001 &&
        period <= 999912 &&
        period % 100 >= 1 &&
        period % 100 <= 12 &&
        delta % months == 0;
  }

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
    account: account,
    periods: periods,
    originals: originals,
    payments: payments,
  );
  Subscription resume() => Subscription(
    anchor,
    cents,
    months,
    used: used,
    account: account,
    periods: periods,
    originals: originals,
    payments: payments,
  );
  Subscription confirm(
    String id,
    int month,
    int amount, {
    int? period,
    String? original,
  }) {
    final billing = period ?? month;
    if (amount != 0 &&
        (payments.containsKey(id) || taken(billing) || !aligned(billing))) {
      return this;
    }
    final dates = Map.of(periods)..remove(id);
    final currency = Map.of(originals)..remove(id);
    if (amount != 0) {
      dates[id] = billing;
      if (original != null) currency[id] = original;
    }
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
      account: account,
      periods: dates,
      originals: currency,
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
    'account': account,
    'periods': periods,
    'originals': originals,
    'payments': payments,
  };
  factory Subscription.read(Map<String, dynamic> v) => Subscription(
    DateTime.parse(v['anchor']),
    v['cents'],
    v['months'],
    skipped: DateTime.tryParse(v['skip'] ?? ''),
    used: DateTime.tryParse(v['used'] ?? ''),
    account: v['account'] ?? '',
    periods: Map<String, int>.from(v['periods'] ?? {}),
    originals: Map<String, String>.from(v['originals'] ?? {}),
    payments: (v['payments'] as Map<String, dynamic>).map(
      (k, x) => MapEntry(k, List<int>.from(x)),
    ),
  );
}

const currencyDigits = {
  'USD': 2,
  'EUR': 2,
  'HKD': 2,
  'GBP': 2,
  'JPY': 0,
  'KWD': 3,
  'CNY': 2,
};
String? originalAmount(String code, String raw) {
  final digits = currencyDigits[code];
  if (digits == null ||
      !RegExp(r'^(0|[1-9][0-9]{0,11})(\.[0-9]{1,3})?$').hasMatch(raw) ||
      !raw.contains(RegExp('[1-9]'))) {
    return null;
  }
  final parts = raw.split('.');
  final fraction = parts.length == 1 ? '' : parts.last;
  if (fraction.length > digits) return null;
  return '$code ${parts.first}${digits == 0 ? "" : ".${fraction.padRight(digits, '0')}"}';
}

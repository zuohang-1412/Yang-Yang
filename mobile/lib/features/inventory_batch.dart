int? unitCents(String value) {
  final parts = value.trim().split('.');
  if (!RegExp(r'^(0|[1-9][0-9]{0,7})(\.[0-9]{1,2})?$').hasMatch(value.trim())) {
    return null;
  }
  return int.parse(parts.first) * 100 +
      (parts.length == 1 ? 0 : int.parse(parts.last.padRight(2, '0')));
}

bool validPurchase(String bought, String expires, DateTime now) {
  bool valid(String s) =>
      RegExp(r'^[1-9]\d{3}-\d\d-\d\d$').hasMatch(s) &&
      DateTime.tryParse('${s}T00:00:00Z')?.toIso8601String().startsWith(s) ==
          true;
  return valid(bought) &&
      valid(expires) &&
      bought.compareTo(now.toIso8601String().substring(0, 10)) <= 0 &&
      bought.compareTo(expires) <= 0;
}

typedef StockBatch = ({
  String id,
  String item,
  int quantity,
  String bought,
  int cents,
  String expires,
});

typedef StockUse = ({String id, String item, String? batch, int quantity});

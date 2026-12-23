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

typedef StockUse = ({
  bool discard,
  String id,
  String item,
  String? batch,
  int quantity,
});

String stockLoss(int? cents, int quantity) {
  if (cents == null) return '成本未知';
  final total = cents * quantity;
  return '损耗 ¥${total ~/ 100}.${(total % 100).toString().padLeft(2, '0')}';
}

typedef DurableCost = ({
  String item,
  String source,
  int revision,
  int repair,
  int resale,
  int times,
});

String moneyCents(int n) =>
    "${n < 0 ? '-' : ''}¥${n.abs() ~/ 100}.${(n.abs() % 100).toString().padLeft(2, '0')}";

String costSummary(int? purchase, int repair, int resale, int times) {
  final basis =
      "购入 ${purchase == null ? '成本未知' : moneyCents(purchase)} ＋ 维修 ${moneyCents(repair)} − 转售 ${moneyCents(resale)}\n累计使用 $times 次";
  if (purchase == null) return '$basis · 无法核算净投入和次均';
  final net = purchase + repair - resale;
  final average = times == 0
      ? '暂无次均'
      : '次均 ${moneyCents(net.sign * ((net.abs() + times ~/ 2) ~/ times))}';
  return '$basis\n净投入 ${moneyCents(net)} · $average';
}

// Historical cost uses the original quantity even after stock movements.
int? batchPurchase(Map<String, dynamic>? batch) =>
    batch == null ? null : (batch['quantity'] as int) * (batch['cents'] as int);
String purchaseBasis(Map<String, dynamic>? batch) {
  if (batch == null) return '未分批，购入成本未知。';
  final source = batch['original'] == null ? '手录单价' : '原单实付分摊单价';
  return "整批购入 ${batch['quantity']} × $source ${moneyCents(batch['cents'])}，不随余量变化。";
}

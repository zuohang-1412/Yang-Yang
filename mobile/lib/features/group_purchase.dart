import 'dart:convert';

import 'package:crypto/crypto.dart';

String purchaseCode(String id) =>
    sha256.convert(utf8.encode(id)).toString().substring(0, 12);

class GroupPurchase {
  GroupPurchase(this.paid, this.count, this.take) {
    if (paid < 1 ||
        paid > 9999999999 ||
        count < 2 ||
        count > 999999 ||
        take < 1 ||
        take >= count) {
      throw const FormatException();
    }
  }
  final int paid, count, take;
  int get mine => (paid * take + count ~/ 2) ~/ count;
  int get other => paid - mine;
  String get payload => jsonEncode([paid, count, take]);
  factory GroupPurchase.read(String raw) {
    if (jsonDecode(raw) case [int p, int n, int t]) {
      return GroupPurchase(p, n, t);
    }
    throw const FormatException();
  }
  static String money(int n) =>
      '${n ~/ 100}.${(n % 100).toString().padLeft(2, '0')}';
  String get summary =>
      '实付方共付 ${money(paid)} 元 · 共 $count 片\n实付方取 $take 片承担 ${money(mine)} 元，另一家取 ${count - take} 片待还 ${money(other)} 元';
}

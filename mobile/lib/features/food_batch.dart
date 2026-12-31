import 'package:flutter/foundation.dart';

/// 包装以自编号标识，冲调以包装和本地分钟标识。相同内容可安全重试。
class FoodBook {
  final rows = <List<String>>[];
  static final amount = RegExp(r'^[0-9]{1,6}(\.[0-9]{1,3})?$');

  void restore(List<String> row) => _append(row, null);
  void add(List<String> input, {DateTime? now}) =>
      _append(input, now ?? DateTime.now());

  void _append(List<String> input, DateTime? now) {
    final r = input.map((v) => v.trim()).toList();
    final pack = r.length == 8;
    if ((!pack && r.length != 5) ||
        r.any(
          (v) =>
              v.isEmpty || v.length > 160 || RegExp(r'[\x00-\x1f]').hasMatch(v),
        )) {
      throw const FormatException('请逐项照录，每项限 160 字，缺失或冲突请先核对包装');
    }
    final time = pack ? r.last : r[1];
    final date = DateTime.tryParse(pack ? '${time}T00:00Z' : '${time}Z');
    if (date == null ||
        date.year < 1 ||
        date
                .toIso8601String()
                .replaceFirst('T', ' ')
                .substring(0, pack ? 10 : 16) !=
            time) {
      throw const FormatException('请按示例填写真实日期和时间，不能晚于现在');
    }
    final same = rows.where((v) => v.first == r.first);
    if (!pack) {
      final can = same.where((v) => v.length == 8).firstOrNull;
      if (can == null || time.compareTo(can.last) < 0) {
        throw const FormatException('请先登记包装，冲调不能早于该罐开封日');
      }
      if (!['克', '平勺'].contains(r[3]) ||
          [
            r[2],
            r[4],
          ].any((s) => !amount.hasMatch(s) || double.parse(s) <= 0)) {
        throw const FormatException('用量与水量须为正数，最多六位整数、三位小数，单位用克或平勺');
      }
    }
    for (final v in same) {
      if (v.length != r.length || (!pack && v[1] != time)) continue;
      if (listEquals(v, r)) return;
      throw FormatException(pack ? '包装编号已用，换罐请另编号' : '该罐同分钟已有不同实记，请核对');
    }
    // UTC 只用于无时区的日历校验，历史钟面不随设备时区改变。
    if (now != null &&
        date.isAfter(
          DateTime.utc(now.year, now.month, now.day, now.hour, now.minute),
        )) {
      throw const FormatException('开封和冲调时间不能晚于现在');
    }
    rows.add(List.unmodifiable(r));
  }
}

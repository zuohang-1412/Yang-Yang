import 'dart:convert';

import 'package:share_plus/share_plus.dart';

import 'diary_store.dart';

// Tests intercept the final handoff, after verification and real file creation.
Future<ShareResult> Function(ShareParams)? healthDelivery;

String healthSummary(
  List<Visit> rows,
  String from,
  String through,
  Set<String> kinds,
) {
  bool valid(String day) =>
      RegExp(r'^[1-9]\d{3}-\d\d-\d\d$').hasMatch(day) &&
      DateTime.tryParse('${day}T00:00Z')?.toIso8601String().substring(0, 10) ==
          day;
  if (!valid(from) || !valid(through) || from.compareTo(through) > 0) {
    throw const FormatException('请按 YYYY-MM-DD 输入有效日期，开始日不能晚于结束日');
  }
  final replaced = rows.map((v) => v.previous).toSet();
  final entries = <Map<String, String>>[];
  for (final v in rows) {
    final time = v.at.toLocal().toString().substring(0, 16);
    final day = time.substring(0, 10);
    if (replaced.contains(v.id) ||
        !kinds.contains(v.kind) ||
        day.compareTo(from) < 0 ||
        day.compareTo(through) > 0) {
      continue;
    }
    entries.add({
      '类别': v.kind,
      v.kind == '复诊安排' ? '计划时间' : '发生时间': time,
      '内容': v.value,
      if (v.unit.isNotEmpty) '单位': v.unit,
      '来源': v.source,
      if (v.clinic.isNotEmpty) '机构': v.clinic,
      if (v.doctor.isNotEmpty) '医生': v.doctor,
      '录入时间': v.saved.toLocal().toString().substring(0, 16),
      if (v.previous != null) '版本': '已更正',
    });
  }
  return const JsonEncoder.withIndent('  ').convert(entries);
}

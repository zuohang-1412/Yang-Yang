import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/health_export.dart';

void main() {
  test('全历史先去旧版，首尾自然日均含，保留原单位和来源，字段白名单', () {
    final start = DateTime(2026, 2, 1);
    final rows = [
      Visit('体温', start, '98.60', '℉', '纸本', author: '私人编号', attached: true),
      Visit('体温', DateTime(2026, 2, 2, 23, 59), '37', '℃', '实测'),
      Visit('体温', DateTime(2026, 2, 3), '38', '℃', '界外', previous: 'old'),
      Visit('体温', start, '39', '℃', '旧版', id: 'old'),
      Visit('症状', start, '其他', '', '口述'),
    ];
    final result = healthSummary(rows, '2026-02-01', '2026-02-02', {'体温'});
    expect(jsonDecode(result), hasLength(2));
    for (final s in ['98.60', '℉', '纸本', '37', '℃', '实测']) {
      expect(result, contains(s));
    }
    for (final s in ['私人编号', '附件', '界外', '旧版', '其他']) {
      expect(result, isNot(contains(s)));
    }
    expect(
      () => healthSummary(rows, '2026-02-29', '2026-03-01', {'体温'}),
      throwsFormatException,
    );
    expect(
      () => healthSummary(rows, '2026-02-02', '2026-02-01', {'体温'}),
      throwsFormatException,
    );
    expect(healthSummary(rows, '2026-02-01', '2026-02-02', {}), '[]');
  });

  test('跨年多选区分复诊安排与实测，保留输入的小数和单位', () {
    final rows = [
      Visit(
        '黄疸测量',
        DateTime(2025, 12, 31, 23, 59),
        '2.00',
        'μmol/L',
        '仪器',
        clinic: '虚构门诊',
        doctor: '甲',
      ),
      Visit('复诊安排', DateTime(2026), '复查', '', '预约单'),
      Visit('症状', DateTime(2025, 12, 30, 23, 59), '范围外', '', '口述'),
    ];
    final result = jsonDecode(
      healthSummary(rows, '2025-12-31', '2026-01-01', {'复诊安排', '黄疸测量', '症状'}),
    ) as List;
    expect(result, hasLength(2));
    expect(result.first['内容'], '2.00');
    expect(result.first['单位'], 'μmol/L');
    expect(result.first['机构'], '虚构门诊');
    expect(result.last['计划时间'], '2026-01-01 00:00');
    expect(result.last.containsKey('发生时间'), isFalse);
  });
}

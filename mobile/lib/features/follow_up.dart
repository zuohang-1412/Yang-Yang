import 'dart:convert';

import 'package:flutter/foundation.dart';

DateTime day(String text) {
  final value = DateTime.tryParse('${text}T00:00:00Z');
  if (value == null ||
      value.year < 1 ||
      value.toIso8601String().split('T').first != text) {
    throw const FormatException('请按年-月-日填写有效日期');
  }
  return value;
}

DateTime halfYear(DateTime start) {
  final end = DateTime.utc(start.year, start.month + 7, 0);
  return DateTime.utc(end.year, end.month, start.day.clamp(1, end.day));
}

const benefits = ['自购', '借测', '赠送', '付费合作', '返利'];
const verdicts = ['推荐', '继续观察', '不推荐'];

class ReviewEvent {
  ReviewEvent(
    List<String> parts,
    this.type,
    this.date,
    this.note,
    this.benefit,
    this.score, {
    this.verdict = '继续观察',
  }) : item = List.unmodifiable(parts);
  final List<String> item;
  final String type, date, note, benefit, verdict;
  final int? score;
  Map<String, Object> get summary => {
    '阶段': type,
    '利益': benefit,
    '感受': verdict,
    '评分': ?score,
  };
  Map<String, Object> get json => {
    '商品信息': item,
    '日期': date,
    '原文': note,
    ...summary,
  };
  bool matches(ReviewEvent other) => listEquals(item, other.item);
}

class ReviewBook {
  ReviewBook(String raw, this.today) {
    try {
      final rows = jsonDecode(raw) as List;
      for (final row in rows) {
        final event = ReviewEvent(
          List<String>.from(row['商品信息']),
          row['阶段'],
          row['日期'],
          row['原文'],
          row['利益'],
          row['评分'],
          verdict: row['感受'],
        );
        if (!setEquals(event.json.keys.toSet(), (row as Map).keys.toSet())) {
          throw const FormatException();
        }
        _append(event);
      }
    } catch (_) {
      throw const FormatException('无法核对本机记录，请检查日期和存储后重试');
    }
  }
  final DateTime today;
  final events = <ReviewEvent>[];
  String get raw => jsonEncode(events.map((e) => e.json).toList());
  void add(ReviewEvent e) {
    if (day(e.date).isAfter(today)) throw const FormatException("不能填写未来日期");
    _append(e);
  }

  void _append(ReviewEvent e) {
    if (events.length >= 100) throw const FormatException('本机最多保存 100 条记录');
    if (e.item.length != 4 ||
        e.item.any((s) => s.trim() != s || s.isEmpty || s.length > 40) ||
        e.note.trim().isEmpty ||
        e.note.length > 300 ||
        !benefits.contains(e.benefit) ||
        !verdicts.contains(e.verdict) ||
        !['首购', '半年追评', '单次使用'].contains(e.type)) {
      throw const FormatException('请填全商品、批次与原文，并选择利益关系和感受');
    }
    final when = day(e.date);
    final history = events.where(e.matches);
    if (e.type == '首购') {
      if (history.isNotEmpty) throw const FormatException('此款此批已有首购，请从记录中选择追评');
    } else {
      if (history.isEmpty) throw const FormatException('请先记录此款此批首购');
      final start = day(history.first.date);
      if (when.isBefore(start)) throw const FormatException('不能早于首购');
      if (e.type == '半年追评' && when.isBefore(halfYear(start))) {
        throw const FormatException('首购尚未满六个自然月');
      }
    }
    if (e.type == '单次使用'
        ? ![1, 2, 3, 4, 5].contains(e.score)
        : e.score != null) {
      throw const FormatException('请为本次使用选择 1 至 5 分');
    }
    if (e.type != '单次使用' &&
        history.any((old) => old.type == e.type && old.date == e.date)) {
      throw const FormatException('同一批次同一天此类评价已保存');
    }
    events.add(e);
  }

  String draft(ReviewEvent first, {ReviewEvent? through}) => jsonEncode({
    '商品': first.item[0],
    '型号': first.item[1],
    '规格': first.item[2],
    '记录': events
        .take(through == null ? events.length : events.indexOf(through) + 1)
        .where(first.matches)
        .map((e) => e.summary)
        .toList(),
  });
}

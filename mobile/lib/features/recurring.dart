import 'dart:math';

import 'package:lunar/lunar.dart';
import 'package:timezone/data/latest.dart' as database;
import 'package:timezone/timezone.dart' as tz;

// UTC containers here represent civil fields, never elapsed local days.
Lunar _lunar(DateTime d) => Solar.fromYmd(d.year, d.month, d.day).getLunar();
String lunarLabel(DateTime d) {
  final l = _lunar(d);
  return '${l.getMonthInChinese()}月${l.getDayInChinese()}';
}

Iterable<DateTime> seriesDates(DateTime anchor, String mode) sync* {
  final lunar = mode == '农历每年' ? _lunar(anchor) : null;
  for (int i = 0; ; i++) {
    if (lunar != null) {
      final y = lunar.getYear() + i;
      final year = LunarYear.fromYear(y);
      final month =
          year.getMonth(lunar.getMonth()) ??
          year.getMonth(lunar.getMonth().abs())!;
      final s = Lunar.fromYmd(
        y,
        month.getMonth(),
        min(lunar.getDay(), month.getDayCount()),
      ).getSolar();
      yield DateTime.utc(
        s.getYear(),
        s.getMonth(),
        s.getDay(),
        anchor.hour,
        anchor.minute,
      );
    } else if (mode == '每周') {
      yield anchor.add(Duration(days: i * 7));
    } else {
      final end = DateTime.utc(
        anchor.year,
        anchor.month + 1 + i * (mode == '每月' ? 1 : 12),
        0,
      );
      yield DateTime.utc(
        end.year,
        end.month,
        min(anchor.day, end.day),
        anchor.hour,
        anchor.minute,
      );
    }
  }
}

final _locations = () {
  database.initializeTimeZones();
  return tz.timeZoneDatabase.locations;
}();
List<DateTime> resolveWall(DateTime wall, String zone) {
  if (zone == "UTC") return [wall];
  final location = _locations[zone]!;
  final result = <DateTime>{};
  for (final offset in location.zones.map((z) => z.offset).toSet()) {
    final instant = wall.subtract(offset);
    if (location.timeZone(instant.millisecondsSinceEpoch).offset == offset) {
      result.add(instant);
    }
  }
  return result.toList()..sort();
}

class RepeatPlan {
  RepeatPlan(
    this.title,
    this.source,
    this.mode,
    this.zone,
    this.anchor,
    this.alert, {
    this.changes = const {},
  });
  final String title, source, mode, zone;
  final DateTime anchor;
  final bool alert;
  final Map<String, String?> changes;
  Map<String, dynamic> toJson() => {
    'title': title,
    'source': source,
    'mode': mode,
    'zone': zone,
    'anchor': anchor.toIso8601String(),
    'alert': alert,
    'changes': changes,
  };
  factory RepeatPlan.read(Map<String, dynamic> json) => RepeatPlan(
    json['title'],
    json['source'],
    json['mode'],
    json['zone'],
    DateTime.parse(json['anchor']),
    json['alert'],
    changes: Map<String, String?>.from(json['changes']),
  );
  RepeatPlan change(int i, DateTime? wall) => RepeatPlan(
    title,
    source,
    mode,
    zone,
    anchor,
    alert,
    changes: {...changes, '$i': wall?.toIso8601String()},
  );
  late final dates = seriesDates(anchor, mode).take(12).toList();
  DateTime? wall(int i) => !changes.containsKey('$i')
      ? dates[i]
      : changes['$i'] == null
      ? null
      : DateTime.parse(changes['$i']!);
  List<DateTime> times(int i) =>
      wall(i) == null ? [] : resolveWall(wall(i)!, zone);
  Iterable<String> due(DateTime now) sync* {
    if (!alert) return;
    for (final i in dates.asMap().keys) {
      final instant = times(i).firstOrNull;
      if (instant != null &&
          !instant.isAfter(now) &&
          now.difference(instant) < const Duration(minutes: 1)) {
        yield 'repeat:${instant.millisecondsSinceEpoch}';
      }
    }
  }
}

Set<DateTime> reminderSlots(Iterable<RepeatPlan> plans) => {
  for (final p in plans)
    if (p.alert)
      for (final i in p.dates.asMap().keys) ?p.times(i).firstOrNull,
};

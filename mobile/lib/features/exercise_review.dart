// 旧数据没有可信的首次起点，不能用排除暂停的有效秒数倒推。
bool overlapsTraining(Map row, DateTime point) {
  final first = row['firstAt'] as int?;
  final end = row['endedAt'] as int?;
  if (end == null) {
    return point.isBefore(
      DateTime.parse(row['at']).add(const Duration(minutes: 1)),
    );
  }
  final at = point.millisecondsSinceEpoch;
  return at <= end && (first == null || first > end || at >= first);
}

int readDuration(String raw) {
  if (!RegExp(r'^[1-9][0-9]{0,11}$').hasMatch(raw)) {
    throw const FormatException();
  }
  return int.parse(raw);
}

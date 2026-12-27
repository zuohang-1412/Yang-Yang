const moods = ['轻松', '开心', '平静', '难过', '生气', '紧张'];
const fields = ['学习目标', '学习实际', '阅读目标', '阅读实际', '运动目标', '运动实际'];
String habitDay(DateTime now, int offset) => DateTime(
  now.year,
  now.month,
  now.day + offset,
).toIso8601String().split('T').first;
Map<String, String> habitValues(
  Map<String, String> old,
  String field,
  String value,
) {
  if (field == '心情'
      ? !moods.contains(value)
      : !fields.contains(field) ||
            !RegExp(r'^[0-9]{1,4}$').hasMatch(value) ||
            int.parse(value) > 1440) {
    throw const FormatException();
  }
  return {...old, field: value};
}

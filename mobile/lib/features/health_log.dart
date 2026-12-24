import 'dart:convert';

typedef HealthLog = ({String version, Map<String, List<String>> days});

class HealthInputError extends FormatException {
  const HealthInputError(super.message);
}

void validateDay(String date, List<String> notes) {
  if (!RegExp(r'^[1-9]\d{3}-\d\d-\d\d$').hasMatch(date) ||
      DateTime.tryParse('${date}T00:00Z')?.toIso8601String().substring(0, 10) !=
          date) {
    throw const HealthInputError('请输入有效日期 YYYY-MM-DD');
  }
  if (notes.length != 3 ||
      notes.every((s) => s.trim().isEmpty) ||
      notes.any((s) => s.length > 2000)) {
    throw const HealthInputError('至少填写一项，每项最多 2000 个字符');
  }
}

HealthLog readHealthLog(String? raw, String context) {
  final days = <String, List<String>>{};
  var version = 'empty';
  if (raw != null) {
    final data = jsonDecode(raw) as Map<String, dynamic>;
    version = data['version'] as String;
    for (final entry in (data['days'] as Map<String, dynamic>).entries) {
      final notes = List<String>.unmodifiable(entry.value as List);
      validateDay(entry.key, notes);
      days[entry.key] = notes;
    }
  }
  return (version: '$context:$version', days: Map.unmodifiable(days));
}

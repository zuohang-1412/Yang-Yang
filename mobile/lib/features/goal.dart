import 'package:uuid/uuid.dart';

class Goal {
  const Goal(
    this.title,
    this.category,
    this.progress,
    this.status, [
    this.id = '',
    this.start = 0,
    this.end = 0,
    this.remind = false,
  ]);
  final String title, category, progress, status, id;
  final int start, end;
  final bool remind;
  Goal plan(int from, int to, bool alert) =>
      Goal(title, category, progress, status, id, from, to, alert);
  bool overlaps(int from, int to) =>
      start < end && from < to && start < to && from < end;
  bool due(int now) => remind && status == '进行中' && start <= now && now < end;
  Goal identified() => id.isEmpty
      ? Goal(
          title,
          category,
          progress,
          status,
          const Uuid().v4(),
          start,
          end,
          remind,
        )
      : this;
  Goal edit(String title, String category, String progress) =>
      Goal(title, category, progress, status, id, start, end, remind);
  Goal withStatus(String value) =>
      Goal(title, category, progress, value, id, start, end, remind);
  Map<String, String> toJson() => {
    if (id.isNotEmpty) 'id': id,
    if (start < end) ...{'start': '$start', 'end': '$end', 'remind': '$remind'},
    'title': title,
    'category': category,
    'progress': progress,
    'status': status,
  };
  factory Goal.fromJson(Map<String, dynamic> json) => Goal(
    json['title'] as String,
    json['category'] as String,
    json['progress'] as String,
    json['status'] as String,
    json['id'] as String? ?? '',
    int.parse(json['start'] ?? '0'),
    int.parse(json['end'] ?? '0'),
    json['remind'] == 'true',
  );
}

String goalStamp(int ms) => DateTime.fromMillisecondsSinceEpoch(
  ms,
  isUtc: true,
).add(const Duration(hours: 8)).toString().substring(0, 16);
int? goalTime(String text) {
  final ms = DateTime.tryParse('$text+08:00')?.millisecondsSinceEpoch;
  return ms != null && goalStamp(ms) == text ? ms : null;
}

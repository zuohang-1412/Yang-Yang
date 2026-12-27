import 'package:uuid/uuid.dart';

class Goal {
  const Goal(
    this.title,
    this.category,
    this.progress,
    this.status, [
    this.id = '',
  ]);
  final String title, category, progress, status, id;
  Goal identified() => id.isEmpty
      ? Goal(title, category, progress, status, const Uuid().v4())
      : this;
  Goal edit(String title, String category, String progress) =>
      Goal(title, category, progress, status, id);
  Goal withStatus(String value) => Goal(title, category, progress, value, id);
  Map<String, String> toJson() => {
    if (id.isNotEmpty) 'id': id,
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
  );
}

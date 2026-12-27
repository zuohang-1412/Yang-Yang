class Goal {
  const Goal(this.title, this.category, this.progress, this.status);
  final String title, category, progress, status;
  Goal withStatus(String value) => Goal(title, category, progress, value);
  Map<String, String> toJson() => {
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
  );
}

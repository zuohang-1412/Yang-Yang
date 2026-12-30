// 保持旧版喂养详情和交接摘要可读，字段均为单行。
class FoodTrial {
  const FoodTrial(this.name, this.ingredients, this.observation);
  final String name, ingredients, observation;
  String get note =>
      '〔辅食尝试 v1〕辅食 · $name\n食材 · $ingredients\n观察 · $observation';

  static FoodTrial? read(String note) {
    final parts = note.split('\n');
    const labels = ['〔辅食尝试 v1〕辅食 · ', '食材 · ', '观察 · '];
    if (parts.length != labels.length || note.runes.length > 300) return null;
    for (var i = 0; i < parts.length; i++) {
      if (!parts[i].startsWith(labels[i])) return null;
      parts[i] = parts[i].substring(labels[i].length);
      if (parts[i].trim().isEmpty) return null;
    }
    return FoodTrial(parts[0], parts[1], parts[2]);
  }

  static int meals(Iterable<({String id, String mergedInto})> matches) =>
      matches
          .map((r) => r.mergedInto.isEmpty ? r.id : r.mergedInto)
          .toSet()
          .length;

  bool matches(String query) => [
    name,
    ingredients,
    observation,
  ].any((field) => field.contains(query.trim()));
}

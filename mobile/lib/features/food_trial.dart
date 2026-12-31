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

  bool ate(String query) =>
      query.trim().isEmpty ||
      ingredients.split(RegExp(r"[、,，]")).any((v) => v.trim() == query.trim());
  bool matches(String query) => [
    name,
    ingredients,
    observation,
  ].any((field) => field.contains(query.trim()));
}

class BabyRecipe {
  const BabyRecipe(
    this.name,
    this.stage,
    this.texture,
    this.foods,
    this.steps,
    this.path,
  );
  final String name, stage, texture, foods, steps, path;
  String get version => "20261231-v1";
  String get source => 'https://www.nhs.uk/best-start-in-life/baby/$path/';
  bool accepts(String age, String food, String type) =>
      (age.isEmpty || age == stage) &&
      (type.isEmpty || type == texture) &&
      foods.contains(food.trim());
}

const recipes = [
  BabyRecipe(
    '西兰花泥',
    '6个月起',
    '细泥',
    '西兰花',
    '去梗洗切约200克花球，沸水煮约8分钟至软，沥干打细，放凉。',
    'recipes-and-meal-ideas/broccoli',
  ),
  BabyRecipe(
    '韭葱土豆泥',
    '6个月起',
    '细泥',
    '韭葱、土豆、奶',
    '一个土豆去皮切块煮10分钟，加一根洗净切碎的韭葱再煮约5分钟。软透沥水，拌两汤匙全脂奶或宝宝平时的奶，压细放凉。',
    'recipes-and-meal-ideas/leek-and-potato',
  ),
  BabyRecipe(
    '压碎胡萝卜',
    '7–9个月',
    '压碎',
    '胡萝卜',
    '按阶段指南举例。煮软后按宝宝处理食物的能力压碎，全程陪同。',
    'weaning/what-to-feed-your-baby/7-to-9-months',
  ),
];

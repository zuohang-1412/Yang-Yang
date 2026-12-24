part of 'diary_store.dart';

const favoriteKinds = ['孕期餐', '月子餐', '课程', '音乐'];
const foodUnits = {
  '鸡蛋': '个',
  '番茄': '个',
  '苹果': '个',
  '土豆': '个',
  '胡萝卜': '根',
  '黄瓜': '根',
  '牛奶': '盒',
  '豆腐': '盒',
  '大米': '克',
  '燕麦': '克',
  '牛肉': '克',
  '鸡肉': '克',
  '菠菜': '克',
  '西兰花': '克',
  '南瓜': '克',
  '面粉': '克',
};
typedef MealFavorite = ({
  String kind,
  String title,
  String source,
  String caution,
  String note,
  Map<String, int> foods,
});

String _encodeFavorite(MealFavorite item) {
  if (!favoriteKinds.contains(item.kind) ||
      item.title.trim().isEmpty ||
      item.source.trim().isEmpty ||
      [
        item.title,
        item.source,
        item.caution,
        item.note,
      ].any((s) => s.length > 300) ||
      (favoriteKinds.indexOf(item.kind) > 1 && item.foods.isNotEmpty)) {
    throw StateError('invalid');
  }
  for (final food in item.foods.entries) {
    foodPurchase(food.key, food.value);
  }
  return jsonEncode([
    item.kind,
    item.title,
    item.source,
    item.caution,
    item.note,
    item.foods,
  ]);
}

({String title, int count}) foodPurchase(String name, int amount) {
  final unit = foodUnits[name];
  if (unit == null || amount < 1 || amount > 9999) throw StateError('food');
  return (title: '采购 · $name × $amount $unit', count: amount);
}

typedef Favorites = Map<String, MealFavorite>;

Future<Favorites> mealFavorites(
  String owner,
  Future<bool> Function() verify, {
  String? id,
  MealFavorite? expected,
  MealFavorite? save,
  Set<String>? buy,
}) => _queued(owner, (db) async {
  if (!await verify()) throw StateError('session');
  await db.customStatement(
    'CREATE TABLE IF NOT EXISTS meal_favorites(id TEXT PRIMARY KEY, content TEXT NOT NULL)',
  );
  final result = <String, MealFavorite>{};
  for (final row
      in await db
          .customSelect('SELECT * FROM meal_favorites ORDER BY rowid DESC')
          .get()) {
    final data = jsonDecode(row.read<String>('content')) as List;
    final MealFavorite item = (
      kind: data[0],
      title: data[1],
      source: data[2],
      caution: data[3],
      note: data[4],
      foods: Map<String, int>.unmodifiable(data[5] as Map),
    );
    _encodeFavorite(item);
    result[row.read<String>('id')] = item;
  }
  if (id != null &&
      (expected == null ||
          result[id] == null ||
          _encodeFavorite(result[id]!) != _encodeFavorite(expected))) {
    throw StateError('changed');
  }
  if (buy != null) {
    final foods = result[id]!.foods;
    if (buy.isEmpty) throw StateError('empty');
    for (final key in buy) {
      final amount = foods[key];
      if (amount == null) throw StateError('changed');
      final pending = await db
          .customSelect(
            'SELECT title FROM todos WHERE author=? AND deleted_ms=0 AND mine=0 AND peer=0',
            variables: [Variable.withString(owner)],
          )
          .get();
      if (pending.any((row) => bagMatches(key, row.read<String>('title')))) {
        throw StateError('duplicate');
      }
      await _insertShopping(db, owner, [foodPurchase(key, amount)], verify);
    }
  } else if (save != null) {
    final key = id ?? const Uuid().v4();
    await db.customStatement(
      'INSERT OR REPLACE INTO meal_favorites VALUES(?,?)',
      [key, _encodeFavorite(save)],
    );
    result[key] = save;
  } else if (id != null) {
    await db.customStatement('DELETE FROM meal_favorites WHERE id=?', [id]);
    result.remove(id);
  }
  if (!await verify()) throw StateError('session');
  return result;
});

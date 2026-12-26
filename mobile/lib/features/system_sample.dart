String unitFor(String category) =>
    const {'体重': 'kg', '身高': 'cm', '步数': '步', '运动距离': 'm'}[category]!;

enum Review { skip, update, confirm, add }

class SystemSample {
  SystemSample(
    this.category,
    this.source,
    this.id,
    this.time,
    this.value,
    this.version, {
    this.recorded = 0,
  });
  final String category, source, id;
  final int time, version, recorded;
  final double value;
  String get unit => unitFor(category);
  Map<String, dynamic> get json => {
    'category': category,
    'source': source,
    'id': id,
    'time': time,
    'value': value,
    'version': version,
    'recorded': recorded,
  };
  factory SystemSample.from(Map data) {
    final s = SystemSample(
      data['category'],
      data['source'],
      data['id'],
      data['time'],
      (data['value'] as num).toDouble(),
      data['version'],
      recorded: data['recorded'] ?? 0,
    );
    if (!['身高', '体重', '步数', '运动距离'].contains(s.category) ||
        s.source.trim().isEmpty ||
        s.id.trim().isEmpty ||
        !s.value.isFinite ||
        s.value <= 0 ||
        (s.category == '步数' && s.value % 1 != 0) ||
        s.time <= 0 ||
        s.version < 0) {
      throw const FormatException();
    }
    DateTime.fromMillisecondsSinceEpoch(s.time);
    return s;
  }
  bool same(SystemSample other) =>
      category == other.category && source == other.source && id == other.id;
  bool near(SystemSample other) =>
      category == other.category &&
      source != other.source &&
      (time - other.time).abs() <= 300000;
  Review review(List<SystemSample> rows) {
    final old = rows.where(same).firstOrNull;
    if (old != null && old.version >= version) return Review.skip;
    if (rows.any(near)) return Review.confirm;
    return old == null ? Review.add : Review.update;
  }

  SystemSample stamp() => SystemSample(
    category,
    source,
    id,
    time,
    value,
    version,
    recorded: DateTime.now().millisecondsSinceEpoch,
  );
  List<SystemSample> apply(List<SystemSample> rows) =>
      review(rows) == Review.skip
      ? rows
      : [this, ...rows.where((r) => !same(r))];
}

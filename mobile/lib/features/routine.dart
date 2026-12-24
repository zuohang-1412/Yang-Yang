import 'dart:convert';

const fields = {
  '目标': ['日常活动', '力量练习'],
  '可用时间': ['5 分钟', '10 分钟', '15 分钟'],
  '器材': ['无器材', '有哑铃'],
  '经验': ['入门', '有基础'],
  '排除项': ['排除跳跃', '不排除跳跃'],
};

enum Movement {
  march('原地踏步'),
  step('左右移步'),
  reach('站姿伸展'),
  squat('徒手半蹲', strength: true),
  raise('站姿提踵', strength: true),
  curl('哑铃弯举', strength: true, weight: true),
  jump('开合跳', jumping: true, advanced: true);

  const Movement(
    this.label, {
    this.strength = false,
    this.weight = false,
    this.jumping = false,
    this.advanced = false,
  });
  final String label;
  final bool strength, weight, jumping, advanced;
}

class TrainingRequest {
  TrainingRequest(Map<String, String> input)
    : values = Map.unmodifiable(input) {
    if (values.length != fields.length ||
        fields.entries.any((e) => !e.value.contains(values[e.key]))) {
      throw const FormatException();
    }
  }
  final Map<String, String> values;
  int get seconds => int.parse(values['可用时间']!.split(' ').first) * 60;
  List<String> get allowed => [
    for (final m in Movement.values)
      if ((!m.weight || values['器材'] == '有哑铃') &&
          (!m.jumping || values['排除项'] == '不排除跳跃') &&
          (!m.advanced || values['经验'] == '有基础') &&
          (values['目标'] != '力量练习' || m.strength))
        m.label,
  ];
  String get prompt => [
    '请为成人生成训练草稿。',
    for (final key in fields.keys) '$key：${values[key]}',
    '仅可选：${allowed.join("、")}。仅返回 JSON 数组 [总秒数,[[动作名,动作秒数,随后间歇秒数],...]]。',
    '2 至 12 步，每步 15 至 90 秒，间歇 5 至 60 秒，末步间歇为 0。用整数，总时长含间歇，恰好 $seconds 秒。',
  ].join('\n');

  String? verify(String response) => parse(response)?.summary;
  Routine? parse(String response) {
    if (response.length > 2000) return null;
    try {
      final data = jsonDecode(response);
      if (data is! List ||
          data.length != 2 ||
          data.first is! int ||
          data.first != seconds) {
        return null;
      }
      return _validate(data.last, generated: true);
    } on FormatException {
      return null;
    }
  }

  Routine? _validate(dynamic steps, {bool generated = false}) {
    if (steps is! List || steps.length < 2 || steps.length > 12) return null;
    int total = 0;
    final rows = <(String, int, int)>[];
    for (final (i, row) in steps.indexed) {
      if (row is! List || row.length != 3 || !allowed.contains(row[0])) {
        return null;
      }
      final work = row[1], rest = row[2];
      if (work is! int ||
          rest is! int ||
          work < 15 ||
          work > 90 ||
          (i == steps.length - 1 ? rest != 0 : rest < 5 || rest > 60)) {
        return null;
      }
      total += work + rest;
      rows.add((row[0], work, rest));
    }
    if (generated && total != seconds) return null;
    return Routine._(this, List.unmodifiable(rows));
  }
}

class Routine {
  Routine._(this.request, this.steps);
  final TrainingRequest request;
  final List<(String, int, int)> steps;
  int get seconds => steps.fold(0, (sum, s) => sum + s.$2 + s.$3);
  String? get issue => seconds > request.seconds
      ? '超过原可用时间，请缩短动作'
      : seconds % 60 != 0
      ? '请将含间歇总时长调至整分钟，还差 ${60 - seconds % 60} 秒'
      : null;
  String get summary => [
    for (final (i, s) in steps.indexed)
      '${i + 1}. ${s.$1} · ${s.$2} 秒 · 间歇 ${s.$3} 秒',
    '总时长 ${seconds ~/ 60} 分钟${seconds % 60 == 0 ? '' : ' ${seconds % 60} 秒'}（含间歇）',
  ].join('\n');

  static Routine read(List data) {
    if (data.length != 2) throw const FormatException();
    final request = TrainingRequest(Map<String, String>.from(data.first));
    final r = request._validate(data.last);
    if (r == null || r.issue != null) throw const FormatException();
    return r;
  }

  List<Object> toJson() => [
    request.values,
    [
      for (final s in steps) [s.$1, s.$2, s.$3],
    ],
  ];
  Routine replace(int index, String name, {int? work}) {
    final rows = steps.toList();
    final seconds = work ?? rows[index].$2;
    if (!request.allowed.contains(name) || seconds < 15 || seconds > 90) {
      throw const FormatException();
    }
    rows[index] = (name, seconds, rows[index].$3);
    return Routine._(request, List.unmodifiable(rows));
  }
}

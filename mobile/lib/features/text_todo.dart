part of 'calendar.dart';

String localMinute(DateTime time) => time.toString().substring(0, 16);

(String, String) parseTodo(String raw, DateTime now) {
  final input = raw.trim();
  final match = RegExp(
    r'^(今天|明天|后天|明早|今晚|明晚|今早|\d{4}-\d\d-\d\d)\s*(上午|下午|早上|晚上|中午)?\s*(?:(\d{1,2})(?:[:：](\d\d)|点(?:(半)|(\d{1,2})分?)?))?\s*',
  ).firstMatch(input);
  if (match == null) return ('', input);
  final day = match[1]!;
  final rest = input.substring(match.end);
  if (match[2] != null && ['明早', '今早', '今晚', '明晚'].contains(day) ||
      RegExp(r'上午|下午|晚上|早上|今天|明天|后天|明早|明晚|今晚|或|\d+点|\d+:\d+').hasMatch(rest)) {
    return ('', input);
  }
  final base = day.contains('-')
      ? DateTime.tryParse(day)
      : DateTime(
          now.year,
          now.month,
          now.day +
              (day.startsWith('明')
                  ? 1
                  : day == '后天'
                  ? 2
                  : 0),
        );
  if (base == null || day.contains('-') && !localMinute(base).startsWith(day)) {
    return ('', input);
  }
  final period = match[2] ?? day;
  final pm = ['下午', '晚上', '今晚', '明晚', '中午'].contains(period);
  final am = ['上午', '早上', '明早', '今早'].contains(period);
  var hour =
      int.tryParse(match[3] ?? '') ??
      (am
          ? 8
          : period == '下午'
          ? 15
          : period == '中午'
          ? 12
          : pm
          ? 19
          : -1);
  if (hour < 0) return (localMinute(base).substring(0, 10), rest);
  if (pm && hour < 12) hour += 12;
  final minute = int.parse(
    match[4] ?? match[6] ?? (match[5] == null ? '0' : '30'),
  );
  final time = DateTime(base.year, base.month, base.day, hour, minute);
  if (time.hour != hour || time.minute != minute || am && hour >= 12) {
    return ('', input);
  }
  return (localMinute(time), rest);
}

class TextTodo extends StatefulWidget {
  const TextTodo({
    super.key,
    required this.home,
    required this.busy,
    required this.onSave,
  });
  final CalendarHome home;
  final bool busy;
  final ValueChanged<Appointment> onSave;
  @override
  State<TextTodo> createState() => _TextTodoState();
}

class _TextTodoState extends State<TextTodo> {
  final raw = TextEditingController(),
      task = TextEditingController(),
      when = TextEditingController(),
      target = TextEditingController();
  String? person, book;
  String error = '';
  int step = 0;
  Appointment? preview;
  @override
  void dispose() {
    for (final c in [raw, task, when, target]) {
      c.dispose();
    }
    super.dispose();
  }

  String parsedDay = '';
  bool get stale => parsedDay != localMinute(DateTime.now()).substring(0, 10);
  void reparse() {
    step = 1;
    person = book = null;
    target.clear();
    preview = null;
    error = '已跨日，请重新解析并选择负责人';
  }

  void review() {
    if (stale) {
      setState(reparse);
      return;
    }
    final time = DateTime.tryParse(when.text);
    final action = task.text.trim(), object = target.text.trim();
    final title =
        '待办 · $action · 对象 $object · 负责人 ${person == null ? '' : label(person!)}';
    setState(() {
      if (time == null ||
          localMinute(time) != when.text ||
          !time.isAfter(DateTime.now())) {
        error = '请填写未来的本地日期和时间，例如 2027-01-02 08:00';
      } else if (action.isEmpty) {
        error = '要做什么？';
      } else if (person == null) {
        error = '谁负责？请核对成员编号';
      } else if (['', '孩子', '小孩', '宝宝'].contains(object) ||
          object.contains('或')) {
        error = '对象是谁？多孩或同名请填写能区分的称呼';
      } else if (book == null) {
        error = '写入哪本日历？请先建立或选择日历';
      } else if (title.length > 120) {
        error = '内容过长，请缩短事项或对象';
      } else {
        error = '';
        preview = Appointment(
          key: const Uuid().v4(),
          book: book!,
          title: title,
          place: '',
          start: time.millisecondsSinceEpoch,
          end: time.add(const Duration(minutes: 30)).millisecondsSinceEpoch,
          day: false,
          first: 0,
          second: 0,
          guests: [
            if (person != widget.home.selfRef) CalendarRef(ref: person!),
          ],
        );
        step = 3;
      }
    });
  }

  String label(String id) {
    final people = widget.home.people;
    final p = people.firstWhere((p) => p.ref == id);
    final duplicate = people.where((x) => x.name == p.name).length > 1;
    return '${p.name} · ${duplicate ? id : id.substring(0, 5)}';
  }

  Widget button(String name, VoidCallback f) =>
      TextButton(onPressed: widget.busy ? null : f, child: Text(name));
  Widget field(String name, TextEditingController c) => TextField(
    key: ValueKey(name),
    controller: c,
    decoration: InputDecoration(labelText: name),
  );
  @override
  Widget build(BuildContext context) {
    final h = widget.home;
    if (step == 0) return button('文字转待办', () => setState(() => step = 1));
    return Column(
      children: [
        if (step == 1) ...[
          if (error.isNotEmpty) Text(error),
          field('一句话，例如明早送孩子', raw),
          button(
            '解析文字',
            () => setState(() {
              final result = parseTodo(raw.text, DateTime.now());
              when.text = result.$1;
              task.text = result.$2;
              parsedDay = localMinute(DateTime.now()).substring(0, 10);
              step = 2;
            }),
          ),
        ] else if (step == 2) ...[
          const Text('请核对建议时间，默认占用30分钟。未识别的日期或时间请补全。'),
          field('本地时间 YYYY-MM-DD HH:mm', when),
          field('要做什么', task),
          field('对象称呼（同名请加区分）', target),
          const Text('谁负责？本人以外的负责人也能看到事项'),
          Wrap(
            children: [
              for (final p in h.people)
                ChoiceChip(
                  label: Text(
                    p.ref == h.selfRef
                        ? '我 · ${label(p.ref)}'
                        : '由 ${label(p.ref)} 负责',
                  ),
                  selected: person == p.ref,
                  onSelected: (_) => setState(() => person = p.ref),
                ),
            ],
          ),
          const Text('写入哪本日历？'),
          Wrap(
            children: [
              for (final b in h.books.split('\n').where((b) => b.isNotEmpty))
                ChoiceChip(
                  label: Text('写入 $b'),
                  selected: book == b,
                  onSelected: (_) => setState(() => book = b),
                ),
            ],
          ),
          if (error.isNotEmpty) Text(error),
          button('预览待办', review),
        ] else ...[
          Text(
            '${h.name} · $book\n${when.text}（本地时间，30分钟）\n${preview!.title}\n${person == h.selfRef ? "仅本人可见" : "本人和负责人可见，未代表对方接受"}',
          ),
          button('修正', () => setState(() => step = 2)),
          button('确认写入日历', () {
            final time = DateTime.fromMillisecondsSinceEpoch(preview!.start);
            if (stale ||
                !time.isAfter(DateTime.now()) ||
                localMinute(time) != when.text) {
              setState(() {
                if (stale) {
                  reparse();
                  return;
                }
                step = 2;
                error = '时间已变化，请重新核对';
              });
              return;
            }
            widget.onSave(preview!);
          }),
        ],
        button(
          '取消待办',
          () => setState(() {
            for (final c in [raw, task, when, target]) {
              c.clear();
            }
            step = 0;
            person = book = null;
            preview = null;
            error = '';
          }),
        ),
      ],
    );
  }
}

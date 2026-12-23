part of 'diary.dart';

final letterWrite = Provider<Future<void> Function(String, String)>(
  (_) =>
      (key, value) => vault.write(key: key, value: value),
);
final letterClock = Provider<DateTime Function()>((_) => DateTime.now);
String letterScope(String owner, String? family, String? member) =>
    'letters.${sha256.convert(utf8.encode(jsonEncode([owner, family, member])))}';
String letterDay(DateTime now) =>
    now.toLocal().toIso8601String().substring(0, 10);
bool futureDay(String day, DateTime now) {
  final d = DateTime.tryParse('${day}T00:00:00Z');
  return day.length == 10 &&
      d != null &&
      d.toIso8601String().substring(0, 10) == day &&
      day.compareTo(letterDay(now)) > 0;
}

class FutureLetters extends ConsumerStatefulWidget {
  const FutureLetters({
    required super.key,
    required this.owner,
    required this.current,
  });
  final String owner;
  String get scope => letterScope(owner, null, null);
  final bool Function() current;
  @override
  ConsumerState<FutureLetters> createState() => _LettersState();
}

class _LettersState extends ConsumerState<FutureLetters>
    with WidgetsBindingObserver {
  final body = TextEditingController(), day = TextEditingController();
  late final Timer timer;
  late final DateTime Function() now;
  List<Map<String, dynamic>> rows = [];
  bool expanded = false, busy = false, ready = false;
  String message = '';
  String? reading, editing, confirm;
  bool get live => mounted && widget.current();
  bool due(Map<String, dynamic> r) =>
      r['state'] == '封存' &&
      (r['day'] as String).compareTo(letterDay(now())) <= 0;
  @override
  void initState() {
    super.initState();
    now = ref.read(letterClock);
    WidgetsBinding.instance.addObserver(this);
    timer = Timer.periodic(const Duration(seconds: 15), (_) => refresh());
    run();
  }

  void refresh() {
    if (live) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      if (editing != null) day.clear();
      reading = confirm = editing = null;
      expanded = false;
      epoch++;
    }
    refresh();
  }

  @override
  void dispose() {
    timer.cancel();
    WidgetsBinding.instance.removeObserver(this);
    body.dispose();
    day.dispose();
    super.dispose();
  }

  int epoch = 0;
  static Future<void> tail = Future.value();
  Future<void> run([String? action, Map<String, dynamic>? row]) async {
    if (!live || busy) return;
    setState(() {
      busy = true;
      message = '';
      reading = null;
    });
    final date = day.text.trim();
    final target = editing;
    final ticket = epoch;
    final before = tail;
    final done = Completer<void>();
    tail = done.future;
    try {
      await before;
      if (!live) return;
      final raw = await vault.read(key: widget.scope);
      if (!live) return;
      final next = (jsonDecode(raw ?? '[]') as List)
          .cast<Map<String, dynamic>>()
          .toList();
      if (action != null && epoch == ticket) {
        if (jsonEncode(next) != jsonEncode(rows)) {
          message = '信封已更新，请重新核对';
        } else {
          if (action == '封存' || action == '改期') {
            if (!futureDay(date, now())) {
              message = '请输入明天或以后的有效日期';
              return;
            }
            if (action == '封存') {
              if (body.text.trim().isEmpty) {
                message = '请先写信';
                return;
              }
              next.add({
                'id': const Uuid().v4(),
                'day': date,
                'body': body.text.trim(),
                'state': '封存',
              });
            } else {
              final index = next.indexWhere((e) => e['id'] == target);
              next[index] = {...next[index], 'day': date};
            }
          } else {
            final item = next.singleWhere((e) => e['id'] == row!['id']);
            if (action == '撤销') {
              item.remove('body');
              item['state'] = '已撤回';
            } else {
              if (!due(item) && item['state'] != '已拆阅') return;
              item['state'] = '已拆阅';
            }
          }
          await ref.read(letterWrite)(widget.scope, jsonEncode(next));
          letterChanges.value++;
          if (!live) return;
          if (action == '拆阅' && confirm == row!['id']) reading = confirm;
          if (action == '封存') body.clear();
          day.clear();
        }
        confirm = editing = null;
      }
      rows = next;
      ready = true;
    } catch (_) {
      if (live) {
        ready = false;
        message = '未能核对本机信封，请重试';
      }
    } finally {
      done.complete();
      if (live) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  Widget button(String label, VoidCallback action) =>
      TextButton(onPressed: busy ? null : action, child: Text(label));
  @override
  Widget build(BuildContext context) {
    if (!live) return const SizedBox.shrink();
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ListTile(
          leading: Image.asset(
            'assets/letter.png',
            width: 44,
            excludeFromSemantics: true,
          ),
          title: const Text(
            '留一封未来的信',
            style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
          ),
          subtitle: const Text('选个日子，再读今天写给自己的话', style: Leaf.caption),
          trailing: Icon(expanded ? Icons.expand_less : Icons.expand_more),
          onTap: busy
              ? null
              : () => setState(() {
                  expanded = !expanded;
                  reading = confirm = editing = null;
                  day.clear();
                }),
        ),
        if (rows.any(due)) const Text('有信到期，请本人确认拆阅'),
        if (message.isNotEmpty) Text(message),
        if (!ready && !busy) button('重新核对信封', () => run()),
        if (expanded && ready) ...[
          const Text('仅给本机的自己 · 到期在时光提示，不会发送给他人'),
          if (editing == null)
            TextField(
              key: const Key('letter-body'),
              controller: body,
              enabled: !busy,
              maxLength: 1000,
              maxLines: 3,
              enableSuggestions: false,
              autocorrect: false,
              decoration: const InputDecoration(labelText: '写给未来的自己'),
            ),
          TextField(
            key: const Key('letter-day'),
            controller: day,
            enabled: !busy,
            decoration: const InputDecoration(labelText: '回看日期 YYYY-MM-DD'),
          ),
          if (editing == null)
            button('封存信件', () => run('封存'))
          else ...[
            Text('改期 · 第${rows.indexWhere((r) => r["id"] == editing) + 1}封'),
            button('确认改期', () => run('改期')),
            button(
              '取消改期',
              () => setState(() {
                editing = null;
                day.clear();
              }),
            ),
          ],
          for (final r in rows.reversed) ...[
            Text(
              '第${rows.indexOf(r) + 1}封 · ${r['day']} · ${due(r) ? '已到期' : r['state']}',
            ),
            if (reading == r['id']) ...[
              Text(r['body']),
              button(
                '收起信纸',
                () => setState(() {
                  reading = null;
                }),
              ),
            ] else if (confirm == r['id']) ...[
              button('确认本人拆阅', () => run('拆阅', r)),
            ] else if (confirm == 'cancel-${r['id']}')
              button('确认撤销第${rows.indexOf(r) + 1}封并清除正文', () => run('撤销', r))
            else if (editing == null)
              Wrap(
                children: [
                  if (r['state'] == '封存') ...[
                    button(
                      '改期',
                      () => setState(() {
                        editing = r['id'];
                        day.clear();
                        confirm = reading = null;
                      }),
                    ),
                    button(
                      '撤销信件',
                      () => setState(() {
                        confirm = 'cancel-${r['id']}';
                        reading = null;
                      }),
                    ),
                  ],
                  if (due(r) || r['state'] == '已拆阅')
                    button(
                      '拆阅',
                      () => setState(() {
                        confirm = r['id'];
                        reading = null;
                      }),
                    ),
                ],
              ),
          ],
        ],
      ],
    );
  }
}

final letterChanges = ValueNotifier(0);
Future<bool> lettersDue(String owner, DateTime now) async {
  final raw = await vault.read(key: letterScope(owner, null, null));
  return (jsonDecode(raw ?? '[]') as List).any(
    (e) =>
        e['state'] == '封存' &&
        (e['day'] as String).compareTo(letterDay(now)) <= 0,
  );
}

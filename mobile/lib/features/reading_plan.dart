import '../api/transport.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../api/client.g.dart';
import 'identity/data/identity_repository.dart';

class ReadingLink extends StatelessWidget {
  const ReadingLink(this.repo, this.owner, {super.key});
  final IdentityRepository repo;
  final String owner;
  @override
  Widget build(BuildContext context) => ListTile(
    leading: const Icon(Icons.menu_book_outlined),
    title: const Text('安排一次阅读'),
    subtitle: const Text('选进度，在本机找空闲时间'),
    onTap: () => Navigator.push(
      context,
      MaterialPageRoute<void>(builder: (_) => _Page(repo, owner)),
    ),
  );
}

class _Page extends StatefulWidget {
  const _Page(this.repo, this.owner);
  final IdentityRepository repo;
  final String owner;
  @override
  State<_Page> createState() => _State();
}

class _State extends State<_Page> with WidgetsBindingObserver {
  final session = IdentityRepository.sessionRevision.value;
  ReadingBoard? board;
  ReadingChange? retry;
  String message = '';
  int epoch = 0;
  bool foreground = true, busy = false;
  Timer? timer;
  final edition = TextEditingController(),
      title = TextEditingController(),
      page = TextEditingController(),
      manual = TextEditingController();
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(clear);
    IdentityRepository.receiptScope.addListener(clear);
    load();
  }

  void clear() {
    timer?.cancel();
    epoch++;
    edition.clear();
    title.clear();
    page.clear();
    manual.clear();
    book = null;
    included = false;
    chosen = "";
    setState(() {
      board = null;

      retry = null;
      busy = false;
      message = '请重新核对家庭与权限';
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    clear();
    if (foreground) load();
  }

  @override
  void dispose() {
    timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(clear);
    IdentityRepository.receiptScope.removeListener(clear);
    edition.dispose();
    title.dispose();
    page.dispose();
    manual.dispose();
    super.dispose();
  }

  String chosen = '';
  ReadingBook? book;
  bool included = false;
  Future<void> load([ReadingChange? command, bool poll = false]) async {
    if (!foreground ||
        busy ||
        session != IdentityRepository.sessionRevision.value) {
      return;
    }
    timer?.cancel();
    final ticket = ++epoch;
    if (!poll) setState(() => busy = true);
    try {
      final next = await widget.repo.authenticatedOwner(
        widget.owner,
        (api, t) =>
            command == null ? api.readingBoard(t) : api.saveReading(command, t),
      );
      if (!mounted || ticket != epoch) return;
      if (!poll || board?.revision != next.revision) {
        clear();
        setState(() {
          board = next;
          message = poll
              ? '资料有变化，请重新选择'
              : command == null
              ? ''
              : command.action == 'plan'
              ? '已加入我的阅读计划'
              : '已记录进度';
        });
      }
      timer = Timer(const Duration(seconds: 5), () => load(null, true));
    } catch (e) {
      if (!mounted || ticket != epoch) return;
      clear();
      setState(() {
        if (e is ApiFailure && e.code == 'network') retry = command;
        message = retry != null
            ? '结果未确定，请用原编号重试'
            : e is ApiFailure && e.code == 'reading_changed'
            ? '课表或进度有变化，请刷新后重新确认'
            : '请核对网络、孩子本人账号、受信设备和监护资格';
      });
    }
  }

  Widget button(String text, VoidCallback action) =>
      OutlinedButton(onPressed: busy ? null : action, child: Text(text));
  String label(String name, String edition) =>
      edition.isEmpty ? name : '$name · $edition';
  void save(String action) {
    final plan = action == 'plan';
    final name = plan ? book!.title : title.text.trim();
    final n = plan ? book!.page : int.tryParse(page.text);
    if (!plan &&
        (name.isEmpty ||
            name.runes.length > 48 ||
            n == null ||
            n < 1 ||
            n > 99999)) {
      setState(() => message = '请填书名和已读页码（1 至 99999）');
      return;
    }
    load(
      ReadingChange(
        operation: const Uuid().v4(),
        revision: board!.revision,
        action: action,
        title: name,
        edition: plan ? book!.edition : edition.text.trim(),
        page: n!,
        slot: plan ? chosen : '',
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final data = board;
    final tomorrow = stamp(beijingNow().add(const Duration(days: 1)))
        .substring(0, 10);
    final slots = data == null || !included || book == null
        ? <String>[]
        : suggestions(data, tomorrow);
    return Scaffold(
      appBar: AppBar(title: const Text('安排一次阅读')),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (busy) const LinearProgressIndicator(),
              if (message.isNotEmpty) Text(message),
              if (data == null && !busy) ...[
                if (retry != null) button('原编号重试', () => load(retry)),
                button('重新核对', () => load()),
              ],
              if (data != null) ...[
                const Text('我的阅读计划 · 北京时间'),
                for (final item in data.plans)
                  ListTile(
                    title: Text(label(item.title, item.edition)),
                    subtitle: Text('${item.slot} · 20 分钟'),
                  ),
                const Divider(),
                const Text('选一条阅读进度 · 仅自己可见'),
                for (final b in data.books)
                  ListTile(
                    title: Text(label(b.title, b.edition)),
                    subtitle: Text(
                      '${b.page == 0 ? "活动卡" : "第 ${b.page} 页"} · 共读 ${b.joint} 次 · 自读 ${b.solo} 次',
                    ),
                    leading: Icon(
                      book == b ? Icons.check_circle : Icons.circle_outlined,
                    ),
                    onTap: busy
                        ? null
                        : () => setState(() {
                            book = b;
                            chosen = '';
                            message = '';
                          }),
                  ),
                ExpansionTile(
                  initiallyExpanded: data.books.isEmpty,
                  title: const Text('补记已读进度'),
                  children: [
                    TextField(
                      controller: title,
                      decoration: const InputDecoration(labelText: '书名（仅本人计划）'),
                    ),
                    TextField(
                      controller: page,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: '读到第几页'),
                    ),
                    TextField(
                      controller: edition,
                      maxLength: 40,
                      decoration: const InputDecoration(
                        labelText: '版本（选填，留空沿用同名进度）',
                      ),
                    ),
                    Wrap(
                      children: [
                        button('记一次共读', () => save('joint')),
                        button('记一次自读', () => save('solo')),
                      ],
                    ),
                  ],
                ),
                CheckboxListTile(
                  value: included,
                  title: const Text('使用我的个人课表'),
                  subtitle: Text(
                    '待上 ${data.lessons.length} 节 · 每节按 60 分钟估算，请核对实际下课时间',
                  ),
                  onChanged: busy
                      ? null
                      : (v) => setState(() {
                          included = v!;
                          chosen = '';
                        }),
                ),
                if (included)
                  for (final lesson in data.lessons)
                    Text('${lesson.slot} · ${lesson.title}'),
                if (included && book != null) ...[
                  const Text('明天 18:00–21:00 · 每次 20 分钟'),
                  if (slots.isEmpty) const Text('明晚没有可用时段，可手填其他时间'),
                  Wrap(
                    spacing: 6,
                    children: [
                      for (final s in slots)
                        button(
                          s,
                          () => setState(() {
                            chosen = s;
                            message = '';
                          }),
                        ),
                    ],
                  ),
                  TextField(
                    controller: manual,
                    onChanged: (_) => setState(() => chosen = ''),
                    decoration: const InputDecoration(
                      labelText: '手填 YYYY-MM-DD HH:mm',
                    ),
                  ),
                  button(
                    '核对手填时间',
                    () => setState(() {
                      chosen = readingFree(data, manual.text.trim())
                          ? manual.text.trim()
                          : '';
                      message = chosen.isEmpty ? '时间有冲突或格式不对，请选未来时段' : '';
                    }),
                  ),
                  if (chosen != '') ...[
                    Text(
                      '《${label(book!.title, book!.edition)}》 · $chosen 起读 20 分钟\n只加入我的计划，不记为已读，不通知家长',
                    ),
                    FilledButton(
                      onPressed: busy ? null : () => save('plan'),
                      child: const Text('确认安排'),
                    ),
                  ],
                  button(
                    '取消选择',
                    () => setState(() {
                      included = false;
                      book = null;
                      manual.clear();
                      chosen = '';
                      message = '';
                    }),
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }
}

DateTime beijingNow() => DateTime.now().toUtc().add(const Duration(hours: 8));
String stamp(DateTime t) =>
    t.toIso8601String().substring(0, 16).replaceFirst('T', ' ');
bool readingFree(ReadingBoard data, String value) {
  if (!RegExp(r'^\d{4}-\d\d-\d\d \d\d:\d\d$').hasMatch(value)) return false;
  final start = DateTime.tryParse('${value}Z');
  if (start == null || stamp(start) != value || !start.isAfter(beijingNow())) {
    return false;
  }
  bool overlaps(String s, int duration) {
    final d = start.difference(DateTime.parse('${s}Z')).inMinutes;
    return d > -20 && d < duration;
  }

  return !data.lessons.any((e) => overlaps(e.slot, 60)) &&
      !data.plans.any((e) => overlaps(e.slot, 20));
}

List<String> suggestions(ReadingBoard data, String day) =>
    [
      for (int i = 0; i <= 160; i++)
        stamp(DateTime.parse('$day 18:00Z').add(Duration(minutes: i))),
    ].where((s) => readingFree(data, s)).fold(<String>[], (result, s) {
      if (result.length < 3 &&
          (result.isEmpty ||
              DateTime.parse('${s}Z')
                      .difference(DateTime.parse('${result.last}Z'))
                      .inMinutes >=
                  20)) {
        result.add(s);
      }
      return result;
    });

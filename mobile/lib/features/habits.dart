import 'goals.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'allowance.dart';
import 'child_privacy.dart';
import 'course_schedule.dart';
import 'diary.dart';
import 'identity/data/identity_repository.dart';
import 'reading_plan.dart';

import 'habit_values.dart';

class DayLink extends StatelessWidget {
  const DayLink(this.repo, this.owner, {super.key});
  final IdentityRepository repo;
  final String owner;
  @override
  Widget build(BuildContext context) => ListTile(
    title: const Text('我的一天'),
    subtitle: const Text('心情、学习、阅读、运动和零花钱'),
    trailing: const Icon(Icons.chevron_right),
    onTap: () {
      final revision = IdentityRepository.sessionRevision.value;
      final scope = IdentityRepository.receiptScope.value;
      bool current() =>
          revision == IdentityRepository.sessionRevision.value &&
          scope == IdentityRepository.receiptScope.value;
      Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (context) {
            Widget link(String title, Widget page) => ListTile(
              title: Text(title),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute<void>(builder: (_) => page),
              ),
            );
            return Scaffold(
              appBar: AppBar(title: const Text('我的一天')),
              body: ListView(
                children: [
                  link('私人日记', const Diary()),
                  link('我的目标', Goals(repo, owner)),
                  link(
                    '写给未来的自己',
                    Scaffold(
                      appBar: AppBar(title: const Text('未来的信')),
                      body: ListenableBuilder(
                        listenable: Listenable.merge([
                          IdentityRepository.sessionRevision,
                          IdentityRepository.receiptScope,
                        ]),
                        builder: (_, _) => current()
                            ? ListView(
                                padding: const EdgeInsets.all(16),
                                children: [
                                  FutureLetters(
                                    key: ValueKey(owner),
                                    owner: owner,
                                    current: current,
                                    expandedInitially: true,
                                  ),
                                ],
                              )
                            : const Center(child: Text('视角已变化，请返回首页重新进入')),
                      ),
                    ),
                  ),
                  link('心情与习惯', HabitsScreen(repo, owner)),
                  link('学习计划', CourseSchedule(repo, owner)),
                  ReadingLink(repo, owner),
                  AllowanceLink(repo, owner),
                  PrivacyLink(repo, owner),
                  const Padding(
                    padding: EdgeInsets.all(16),
                    child: Text('在家务和零花钱里查看储蓄目标。'),
                  ),
                ],
              ),
            );
          },
        ),
      );
    },
  );
}

class HabitsScreen extends StatefulWidget {
  const HabitsScreen(
    this.repo,
    this.owner, {
    this.now = DateTime.now,
    super.key,
  });
  final DateTime Function() now;
  final IdentityRepository repo;
  final String owner;
  @override
  State<HabitsScreen> createState() => _DayState();
}

class _DayState extends State<HabitsScreen> with WidgetsBindingObserver {
  final revision = IdentityRepository.sessionRevision.value;
  late String day = today;
  Map<String, String>? data;
  bool failed = false;
  int epoch = 0;
  late final Timer timer;
  bool active = true;
  late String today = habitDay(widget.now(), 0);
  Route<dynamic>? dialog;
  Timer? midnight;
  void closeEditor() {
    final route = dialog;
    dialog = null;
    if (route != null && route.isActive) route.navigator?.removeRoute(route);
  }

  bool rollover() {
    final now = widget.now();
    final current = habitDay(now, 0);
    if (today == current) return false;
    closeEditor();
    if (day == today || day.compareTo(current) > 0) day = current;
    today = current;
    return true;
  }

  void scheduleMidnight() {
    midnight?.cancel();
    final now = widget.now();
    midnight = Timer(
      DateTime(now.year, now.month, now.day + 1).difference(now),
      () {
        if (active) {
          rollover();
          load();
          scheduleMidnight();
        }
      },
    );
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(lock);
    scheduleMidnight();
    timer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (active && data != null) load(quiet: true);
    });
    load();
  }

  void lock() {
    closeEditor();
    setState(() {
      epoch++;
      data = null;
      failed = true;
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    active = state == AppLifecycleState.resumed;
    if (active) {
      rollover();
      scheduleMidnight();
      load();
    } else {
      lock();
    }
  }

  @override
  void dispose() {
    midnight?.cancel();
    timer.cancel();
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(lock);
    super.dispose();
  }

  Future<void> load({String? field, String? value, bool quiet = false}) async {
    if (rollover() && field != null) {
      await load();
      return;
    }
    final request = ++epoch;
    if (!quiet) {
      setState(() {
        data = null;
        failed = false;
      });
    }
    try {
      if (revision != IdentityRepository.sessionRevision.value) {
        throw StateError('session');
      }
      final result = await widget.repo.privateDay(
        widget.owner,
        day,
        field: field,
        value: value,
      );
      if (mounted && request == epoch) {
        setState(() {
          data = result;
          failed = false;
        });
      }
    } catch (_) {
      if (mounted && request == epoch) lock();
    }
  }

  Future<void> edit(String field) async {
    final selected = day;
    String input = '';
    final answer = await showDialog<String>(
      context: context,
      builder: (context) {
        dialog = ModalRoute.of(context);
        return AlertDialog(
          title: Text('$selected · $field'),
          content: TextField(
            autofocus: true,
            keyboardType: TextInputType.number,
            onChanged: (s) => input = s,
            decoration: const InputDecoration(labelText: '分钟（0–1440）'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, input.trim()),
              child: const Text('保存'),
            ),
          ],
        );
      },
    );
    dialog = null;
    if (!mounted || answer == null || data == null || day != selected) return;
    try {
      habitValues(data!, field, answer);
    } on FormatException {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('请输入 0 到 1440 的整数')));
      return;
    }
    await load(field: field, value: answer);
  }

  void move(int n) {
    day = habitDay(DateTime.parse(day), n);
    load();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('心情与习惯'),
      actions: [
        IconButton(
          tooltip: '重新核对',
          onPressed: data == null && !failed ? null : load,
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: failed
        ? Center(
            child: TextButton(
              onPressed: load,
              child: const Text('请联网核对本人身份，点此重试'),
            ),
          )
        : data == null
        ? const Center(child: CircularProgressIndicator())
        : SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    IconButton(
                      tooltip: '前一天',
                      onPressed: () => move(-1),
                      icon: const Icon(Icons.chevron_left),
                    ),
                    Text(day),
                    IconButton(
                      tooltip: '后一天',
                      onPressed: day.compareTo(habitDay(widget.now(), 0)) < 0
                          ? () => move(1)
                          : null,
                      icon: const Icon(Icons.chevron_right),
                    ),
                  ],
                ),
                const Text('仅本人在本机查看。每天每项保留最后一次填写，实际分钟数请填当天合计。'),
                Text(
                  '心情 · ${data!["心情"] ?? "还没选"}',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final mood in moods)
                      ChoiceChip(
                        label: Text(mood),
                        selected: data!['心情'] == mood,
                        onSelected: (_) => load(field: '心情', value: mood),
                      ),
                  ],
                ),
                for (final field in fields)
                  ListTile(
                    title: Text(
                      data!.containsKey(field)
                          ? '$field · ${data![field]} 分钟'
                          : field,
                    ),
                    trailing: const Icon(Icons.edit_outlined),
                    onTap: () => edit(field),
                  ),
              ],
            ),
          ),
  );
}

import '../../playlist.dart';
import '../../habits.dart';
import "../../voice_notes.dart";
import '../../daily_plan.dart';
import '../../reading_plan.dart';
import '../../bookshelf.dart';
import '../../language_progress.dart';
import '../../child_home.dart';
import '../../personal_tools.dart';
import '../../receipt.dart';
import '../../reminders.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'profile_avatar.dart';
import 'independent_screen.dart';
import '../../family/presentation/invitations_screen.dart';
import '../../today_checklist.dart';

import '../../../app/design.dart';
import '../../../api/client.g.dart';
import '../../assistant.dart';
import '../../diary.dart';
import '../../moment.dart';
import '../../diary_store.dart';
import '../../archive_marks.dart';
import '../../anniversary.dart' show migrateAccountAnniversaries;
import '../data/identity_repository.dart';

class Home extends StatefulWidget {
  const Home({
    required this.profile,
    required this.created,
    required this.openAccount,
    this.personal,
    this.accountBusy = false,
    required this.repository,
    super.key,
  });
  final Profile profile;
  final bool created;
  final VoidCallback openAccount;
  final Widget? personal;
  final bool accountBusy;
  final IdentityRepository repository;

  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> with WidgetsBindingObserver {
  final _scroll = ScrollController();
  final _revision = IdentityRepository.sessionRevision.value;
  Timer? _midnight;
  Timer? _poll;
  MyAgeMode? _age;
  bool _verified = false;
  Set<String> _knownMarks = {};
  DateTime _now = DateTime.now();
  HomeSummary? _summary;
  bool _failed = false;
  bool _checkingLegacyRecords = false;
  bool _checkedLegacyRecords = false;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(_lock);
    _refresh();
  }

  @override
  void dispose() {
    _poll?.cancel();
    _midnight?.cancel();
    IdentityRepository.sessionRevision.removeListener(_lock);
    WidgetsBinding.instance.removeObserver(this);
    _guard.writing.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refresh();
    } else {
      _poll?.cancel();
      _midnight?.cancel();
      _lock();
    }
  }

  @override
  void didUpdateWidget(Home oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.profile.yangyangId != widget.profile.yangyangId ||
        oldWidget.repository != widget.repository) {
      _refresh();
    }
  }

  void _lock() {
    _poll?.cancel();
    _request++;
    setState(() {
      _age = null;
      _summary = null;
      _inbox = [];
      _failed = true;
    });
  }

  Future<void> _refresh({bool polling = false}) async {
    final request = ++_request;
    final now = DateTime.now();
    final tomorrow = DateTime(now.year, now.month, now.day + 1);
    _poll?.cancel();
    _midnight?.cancel();
    _midnight = Timer(tomorrow.difference(now), _refresh);
    if (!polling) {
      setState(() {
        _now = now;
        _age = null;
        _summary = null;
        _failed = false;
        _verified = false;
        _inbox = [];
      });
    }
    final id = widget.profile.yangyangId;
    final repo = widget.repository;
    bool current() =>
        mounted &&
        request == _request &&
        IdentityRepository.sessionRevision.value == _revision &&
        widget.profile.yangyangId == id;
    Future<void> publish(bool verified) async {
      final data = serverRecordsEnabled
          ? await serverHomeSummary(repo, id, now)
          : await homeSummary(id, now, includeRecords: verified);
      if (await repo.diaryOwner() != id) {
        if (current()) _lock();
        return;
      }
      if (current()) {
        setState(() {
          _summary = data;
          _verified = verified;
          _failed = false;
        });
      }
    }

    try {
      if (await repo.diaryOwner() != id || !current()) {
        if (current()) _lock();
        return;
      }
      if (serverRecordsEnabled) {
        if (!polling && _tab == 0) unawaited(_invitations(request, id));
        if (!_checkingLegacyRecords && !_checkedLegacyRecords) {
          unawaited(_migrateAndRefresh(id));
        }
        try {
          final mode = await repo.authenticated(
            (api, token) => api.myAgeMode(token),
          );
          if (!current()) return;
          if (mode.owner != id) return _lock();
          setState(() => _age = mode);
        } catch (_) {
          if (!current()) return;
          setState(() => _age = null);
        }
        await publish(true);
        return;
      }
      if (!polling) {
        if (_tab == 0) unawaited(_invitations(request, id));
        await publish(false);
      }
      if (!current()) return;
      var verified = false;
      try {
        final marks = ArchiveMarks(id);
        await marks.sync(repo);
        if (!current()) return;
        if (polling &&
            _verified &&
            _knownMarks.length == marks.remote.length &&
            _knownMarks.containsAll(marks.remote)) {
          return;
        }
        _knownMarks = marks.remote;
        verified = true;
      } catch (_) {
        /* Leave personal suggestions closed until verified. */
      }
      if (current() && (!polling || verified || _verified)) {
        await publish(verified);
      }
    } catch (_) {
      if (current()) _lock();
    } finally {
      if (current()) {
        void schedule() {
          _poll = Timer(const Duration(seconds: 5), () {
            if (!current()) return;
            if (_tab != 0 ||
                _changing ||
                ModalRoute.of(context)?.isCurrent == false) {
              schedule();
              return;
            }
            unawaited(_refresh(polling: true));
          });
        }

        schedule();
      }
    }
  }

  Future<void> _migrateAndRefresh(String owner) async {
    _checkingLegacyRecords = true;
    try {
      await Future.wait([
        migrateExistingAccountRecords(owner),
        migrateAccountLetters(owner),
        migrateAccountAnniversaries(owner),
      ]);
      _checkedLegacyRecords = true;
      if (mounted && _tab == 0 && widget.profile.yangyangId == owner) {
        await _refresh(polling: true);
      }
    } catch (error) {
      if (serverRecordsEnabled) {
        debugPrint('个人记录迁移未完成 ${error.runtimeType}');
      }
    } finally {
      _checkingLegacyRecords = false;
    }
  }

  int _tab = 0;
  final _guard = DiaryLeaveGuard();
  List<PartnerInvitation> _inbox = const [];
  bool _changing = false;
  bool _current(int request) =>
      mounted &&
      request == _request &&
      IdentityRepository.sessionRevision.value == _revision;

  Future<void> _invitations(int request, String id) async {
    try {
      final result = await widget.repository.authenticated(
        (a, t) => a.myInvitations(t),
      );
      if (!_current(request) ||
          await widget.repository.diaryOwner() != id ||
          !_current(request) ||
          _tab != 0) {
        return;
      }
      setState(
        () => _inbox = result.items
            .where((i) => i.status == 'pending' && i.direction == 'received')
            .toList(),
      );
    } catch (_) {
      // 首页的邀请提示是可选的，离线时不阻断本机日记与日程。
      if (_current(request)) setState(() => _inbox = []);
    }
  }

  bool _choosing = false;

  Future<void> _openMoment(MomentKind kind, {bool create = true}) async {
    if (_tab != 1) {
      await _switch(1);
      if (!mounted || _tab != 1) return;
      await WidgetsBinding.instance.endOfFrame;
    }
    if (mounted &&
        _tab == 1 &&
        IdentityRepository.sessionRevision.value == _revision) {
      _guard.open?.call(kind, create);
    }
  }

  void _openTasks() {
    if (serverRecordsEnabled) {
      unawaited(_openMoment(MomentKind.todo, create: false));
    } else {
      _switch(2);
    }
  }

  Future<void> _add() async {
    if (_choosing || widget.accountBusy || _changing) return;
    _choosing = true;
    try {
      final kind = await showMomentMenu(context);
      if (mounted && kind != null) await _openMoment(kind);
    } finally {
      _choosing = false;
    }
  }

  Future<void> _switch(int next) async {
    if (widget.accountBusy) return;
    if (next == _tab) {
      if (serverRecordsEnabled && next == 1) {
        _guard.open?.call(MomentKind.all, false);
      }
      if (next == 0 && _scroll.hasClients) {
        _scroll.animateTo(
          0,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      }
      return;
    }
    final check = _guard.check;
    if (check != null && !await check()) return;
    if (!mounted) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _tab = next;
      if (next == (serverRecordsEnabled ? 2 : 3)) _inbox = [];
    });
    if (next == 0) {
      letterChanges.value++;
      _refresh();
    }
  }

  Future<void> _complete(String id, String past) async {
    if (_changing) return;
    final owner = widget.profile.yangyangId, request = _request;
    setState(() => _changing = true);
    try {
      await markTodo(
        owner,
        id,
        DateTime.now().millisecondsSinceEpoch,
        () async =>
            await widget.repository.diaryOwner() == owner && _current(request),
        expectedPast: past,
      );
      await cancelTodoReminder(owner, id);
      if (_current(request)) await _refresh();
    } catch (_) {
      if (mounted && _current(request)) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('没有更新待办，请刷新后重试。')));
      }
    } finally {
      if (mounted) setState(() => _changing = false);
    }
  }

  Future<void> _listToday() => openTodayChecklist(
    context,
    widget.repository,
    widget.profile.yangyangId,
    _revision,
  );

  @override
  Widget build(BuildContext context) {
    final profile = widget.profile;
    return PopScope(
      canPop: _tab == 0,
      onPopInvokedWithResult: (popped, _) {
        if (popped || _tab == 0) return;
        if (_guard.back?.call() != true) _switch(0);
      },
      child: Scaffold(
        bottomNavigationBar: ValueListenableBuilder(
          valueListenable: _guard.writing,
          builder: (_, writing, _) => writing && _tab == 1
              ? const SizedBox.shrink()
              : _HomeBar(
                  tab: _tab,
                  onTap: _switch,
                  onAdd: _add,
                  pending: _inbox.isNotEmpty,
                ),
        ),
        body: Stack(
          children: [
            Offstage(
              offstage: _tab != 0,
              child: TickerMode(enabled: _tab == 0, child: _overview(profile)),
            ),
            if (_tab == 1)
              Diary(
                guard: _guard,
                key: const ValueKey('time'),
                initialView: DiaryView.history,
                embedded: true,
              ),
            if (_tab == 2 && !serverRecordsEnabled)
              Diary(
                guard: _guard,
                key: const ValueKey('todo'),
                initialView: DiaryView.todos,
                embedded: true,
              ),
            if (_tab == (serverRecordsEnabled ? 2 : 3))
              const InvitationsScreen(embedded: true),
            if (serverRecordsEnabled && _tab == 3 && widget.personal != null)
              widget.personal!,
          ],
        ),
      ),
    );
  }

  Widget _overview(Profile profile) {
    final date =
        '${_now.month} 月 ${_now.day} 日　星期${"一二三四五六日"[_now.weekday - 1]}';
    final greeting = widget.created
        ? '你好'
        : _now.hour < 6
        ? '夜深了'
        : _now.hour < 12
        ? '早安'
        : _now.hour < 18
        ? '下午好'
        : '晚上好';
    final summary = _summary;
    return SafeArea(
      bottom: false,
      child: RefreshIndicator(
        onRefresh: _refresh,
        child: SingleChildScrollView(
          controller: _scroll,
          physics: const AlwaysScrollableScrollPhysics(),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Stack(
                    children: [
                      Positioned.fill(
                        child: Image.asset(
                          'assets/fields.png',
                          fit: BoxFit.cover,
                          alignment: const Alignment(0, -.26),
                          excludeFromSemantics: true,
                        ),
                      ),
                      const Positioned.fill(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: RadialGradient(
                              center: Alignment.topLeft,
                              radius: 1.05,
                              colors: [
                                Color(0xfffffbef),
                                Color(0xfafffbef),
                                Color(0x00fffbef),
                              ],
                              stops: [0, .38, 1],
                            ),
                          ),
                        ),
                      ),
                      const Positioned.fill(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                Leaf.canvas,
                                Color(0x00f6f8f3),
                                Color(0x00f6f8f3),
                                Leaf.canvas,
                              ],
                              stops: [0, .18, .80, 1],
                            ),
                          ),
                        ),
                      ),
                      Container(
                        constraints: const BoxConstraints(minHeight: 224),
                        padding: const EdgeInsets.fromLTRB(21, 14, 12, 52),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    date,
                                    style: Leaf.caption.copyWith(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const SizedBox(height: 5),
                                  Text(
                                    '$greeting，${profile.nickname}',
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: Leaf.title.copyWith(
                                      fontSize: 28,
                                      letterSpacing: 0,
                                    ),
                                  ),
                                  const SizedBox(height: 14),
                                  AssistantButton(
                                    onSaved: () {
                                      if (mounted && _tab == 0) _refresh();
                                    },
                                  ),
                                ],
                              ),
                            ),
                            ReminderBell(
                              profile.yangyangId,
                              widget.repository,
                              key: ValueKey(profile.yangyangId),
                            ),
                            IconButton(
                              tooltip: '个人空间',
                              onPressed: serverRecordsEnabled
                                  ? () => _switch(3)
                                  : widget.openAccount,
                              icon: Container(
                                padding: const EdgeInsets.all(2),
                                decoration: const BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: Colors.white,
                                ),
                                child: ProfileAvatar(
                                  owner: profile.yangyangId,
                                  preset: profile.avatar,
                                  photo: profile.avatarPhoto,
                                  size: 44,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(19, 0, 19, 28),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (serverRecordsEnabled)
                          ListTile(
                            title: const Text('家庭播单'),
                            onTap: () => openPlaylist(
                              context,
                              widget.repository,
                              profile.yangyangId,
                            ),
                          ),
                        if (serverRecordsEnabled)
                          ListTile(
                            leading: const Icon(Icons.translate),
                            title: const Text('语言进度'),
                            onTap: () => Navigator.push(
                              context,
                              MaterialPageRoute<void>(
                                builder: (_) => LanguageProgress(
                                  widget.repository,
                                  profile.yangyangId,
                                ),
                              ),
                            ),
                          ),
                        if (serverRecordsEnabled)
                          ListTile(
                            leading: const Icon(Icons.menu_book_outlined),
                            title: const Text('家庭书架'),
                            onTap: () => Navigator.push(
                              context,
                              MaterialPageRoute<void>(
                                builder: (_) => Bookshelf(
                                  widget.repository,
                                  profile.yangyangId,
                                ),
                              ),
                            ),
                          ),
                        if (_age case final mode? when mode.mode.isNotEmpty)
                          if (mode.mode == 'school') ...[
                            Text(ageTitle(mode.mode), style: Leaf.title),
                            ReadingLink(widget.repository, profile.yangyangId),
                          ] else
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(ageTitle(mode.mode)),
                              subtitle: Text(
                                mode.independent
                                    ? '已由本人独立管理'
                                    : switch (mode.mode) {
                                        'school' => '用本人账号登录，家长仍可按授权协助。',
                                        'teen' => '可申请独立管理，需全部有效监护人确认。',
                                        'ordinary' => '原记录和管理状态保留。本人核验后可结束代管。',
                                        'shared' => '和家长一起读，成长由家长代记。',
                                        _ => '请先核对档案生日。',
                                      },
                              ),
                              trailing:
                                  mode.mode == 'teen' || mode.mode == 'ordinary'
                                  ? const Icon(Icons.chevron_right)
                                  : null,
                              onTap:
                                  mode.mode != 'teen' && mode.mode != 'ordinary'
                                  ? null
                                  : () async {
                                      await Navigator.of(context).push(
                                        MaterialPageRoute<void>(
                                          builder: (_) =>
                                              const IndependentScreen(),
                                        ),
                                      );
                                      if (mounted &&
                                          _revision ==
                                              IdentityRepository
                                                  .sessionRevision
                                                  .value) {
                                        await _refresh();
                                      }
                                    },
                            ),
                        if (const {
                          'school',
                          'teen',
                          'ordinary',
                        }.contains(_age?.mode))
                          DayLink(widget.repository, profile.yangyangId),
                        // The local-only build has no central add button or My tab.
                        if (!serverRecordsEnabled) ...[
                          const SizedBox(height: 9),
                          OutlinedButton.icon(
                            icon: const Icon(Icons.mic_none),
                            label: const Text("记一笔 · 语音记小事"),
                            onPressed: () => Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) => VoiceNotes(
                                  widget.repository,
                                  profile.yangyangId,
                                ),
                              ),
                            ),
                          ),
                          ReceiptEntry(profile.yangyangId, widget.repository),
                          PlanEntry(profile.yangyangId, widget.repository),
                          PersonalTools(profile.yangyangId, widget.repository),
                        ],
                        _Heading('今日待办', '全部待办', _openTasks),
                        if (summary != null)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Text(
                              !_verified
                                  ? '记录待核对 · 待办 ${summary.todayTodos} 项'
                                  : '今天记录 ${summary.todayRecords} 条 · 待办 ${summary.todayTodos} 项',
                              style: Leaf.caption,
                            ),
                          ),
                        Surface(
                          padding: 0,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (summary == null)
                                Padding(
                                  padding: const EdgeInsets.all(16),
                                  child: _status(),
                                )
                              else if (summary.todos.isEmpty)
                                const ListTile(
                                  leading: Icon(
                                    Icons.check_circle_outline_rounded,
                                    color: Leaf.green,
                                  ),
                                  title: Text('今天还没有待办', style: Leaf.caption),
                                )
                              else
                                for (final item in summary.todos)
                                  ListTile(
                                    horizontalTitleGap: 6,
                                    contentPadding: const EdgeInsets.only(
                                      left: 4,
                                      right: 16,
                                    ),
                                    leading: IconButton(
                                      onPressed: _changing
                                          ? null
                                          : () => _complete(item.id, item.past),
                                      tooltip: '完成 · ${item.title}',
                                      icon: const Icon(
                                        Icons.circle_outlined,
                                        color: Color(0xff719c88),
                                      ),
                                    ),
                                    title: Text(
                                      item.title,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 16,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                    trailing: item.due == 0
                                        ? null
                                        : Text(
                                            minuteLabel(
                                              DateTime.fromMillisecondsSinceEpoch(
                                                item.due,
                                              ),
                                            ).substring(11),
                                            style: Leaf.caption,
                                          ),
                                    onTap: _openTasks,
                                  ),
                              if ((summary?.todayTodos ?? 0) > 0)
                                TextButton.icon(
                                  icon: const Icon(
                                    Icons.checklist_rounded,
                                    size: 19,
                                  ),
                                  onPressed: _listToday,
                                  label: Text(
                                    '整理今天的 ${summary!.todayTodos} 项待办',
                                  ),
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 10),
                        if (_tab == 0 && !_failed)
                          ChildHome(
                            widget.repository,
                            profile.yangyangId,
                            mode: serverRecordsEnabled
                                ? ChildHomeMode.pinned
                                : ChildHomeMode.inline,
                            key: ValueKey((profile.yangyangId, _revision)),
                          ),
                        _Heading('最近时光', '全部时光', () => _switch(1)),
                        Surface(
                          padding: 3,
                          child: Column(
                            children: [
                              if (summary == null)
                                Padding(
                                  padding: const EdgeInsets.all(16),
                                  child: _status(),
                                )
                              else if (!_verified)
                                const Padding(
                                  padding: EdgeInsets.all(16),
                                  child: Text(
                                    '联网核对本人归档后显示最近记录',
                                    style: Leaf.caption,
                                  ),
                                )
                              else if (summary.recent.isEmpty)
                                ListTile(
                                  leading: Image.asset(
                                    'assets/journal.png',
                                    width: 66,
                                    excludeFromSemantics: true,
                                  ),
                                  title: const Text(
                                    serverRecordsEnabled ? '还没有记录' : '还没有日记',
                                  ),
                                  subtitle: const Text(
                                    serverRecordsEnabled
                                        ? '点底部的「＋」，记下今天的小事'
                                        : '在「时光」里写下第一篇日记',
                                    style: Leaf.caption,
                                  ),
                                )
                              else
                                for (final entry in summary.recent.take(1))
                                  ListTile(
                                    leading: ClipRRect(
                                      borderRadius: BorderRadius.circular(12),
                                      child: Image.asset(
                                        entry.date
                                            ? 'assets/sea.png'
                                            : 'assets/painting.png',
                                        width: 74,
                                        height: 55,
                                        fit: BoxFit.cover,
                                        excludeFromSemantics: true,
                                      ),
                                    ),
                                    title: Text(
                                      '${entry.date
                                          ? "约会"
                                          : serverRecordsEnabled
                                          ? "记录"
                                          : "记事"} · ${entry.subject}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    subtitle: Text(
                                      entry.day,
                                      style: Leaf.caption,
                                    ),
                                    trailing: const Icon(
                                      Icons.chevron_right_rounded,
                                    ),
                                    onTap: () => _switch(1),
                                  ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _status() => _failed
      ? TextButton(onPressed: _refresh, child: const Text('未能读取记录，点此重试'))
      : const Text('正在读取记录…', style: Leaf.caption);
}

class _Heading extends StatelessWidget {
  const _Heading(this.title, this.action, this.onTap);
  final String title, action;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(child: Text(title, style: Leaf.title)),
      Flexible(
        child: Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            onPressed: onTap,
            label: Text(action),
            style: TextButton.styleFrom(
              padding: EdgeInsets.zero,
              textStyle: Leaf.caption,
            ),
            iconAlignment: IconAlignment.end,
            icon: const Icon(Icons.chevron_right_rounded, size: 18),
          ),
        ),
      ),
    ],
  );
}

class _HomeBar extends StatelessWidget {
  const _HomeBar({
    required this.tab,
    required this.onTap,
    required this.pending,
    required this.onAdd,
  });
  final int tab;
  final bool pending;
  final VoidCallback onAdd;
  final ValueChanged<int> onTap;
  static const sections = [
    ('首页', Icons.home_outlined, Icons.home_rounded),
    ('时光', Icons.photo_library_outlined, Icons.photo_library_rounded),
    if (!serverRecordsEnabled)
      ('待办', Icons.checklist_rounded, Icons.fact_check_rounded),
    ('家人', Icons.people_outline_rounded, Icons.people_rounded),
    if (serverRecordsEnabled)
      ('我的', Icons.person_outline_rounded, Icons.person_rounded),
  ];
  @override
  Widget build(BuildContext context) => Material(
    color: Colors.white,
    child: SafeArea(
      top: false,
      child: Row(
        children: [
          for (final (i, item) in sections.indexed) ...[
            if (i == 2 && serverRecordsEnabled)
              SizedBox(
                width: 64,
                height: 56,
                child: Center(
                  child: IconButton.filled(
                    tooltip: '新建',
                    key: const ValueKey('quick-add'),
                    onPressed: onAdd,
                    style: IconButton.styleFrom(
                      backgroundColor: Leaf.green,
                      foregroundColor: Colors.white,
                      fixedSize: const Size.square(48),
                    ),
                    icon: const Icon(Icons.add_rounded, size: 29),
                  ),
                ),
              ),
            Expanded(
              child: Semantics(
                selected: i == tab,
                button: true,
                child: InkWell(
                  onTap: () => onTap(i),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Badge(
                          isLabelVisible:
                              pending && i == (serverRecordsEnabled ? 2 : 3),
                          backgroundColor: const Color(0xffdc784c),
                          child: Icon(
                            i == tab ? item.$3 : item.$2,
                            color: i == tab ? Leaf.green : Leaf.soft,
                            size: 25,
                          ),
                        ),
                        Text(
                          item.$1,
                          style: TextStyle(
                            height: 1.55,
                            fontSize: 12,
                            fontWeight: i == tab
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: i == tab ? Leaf.green : Leaf.soft,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    ),
  );
}

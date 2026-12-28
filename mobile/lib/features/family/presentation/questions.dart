import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../../../app/design.dart';
import '../../identity/data/identity_repository.dart';

class QuestionsPage extends StatefulWidget {
  const QuestionsPage(this.family, this.partner, this.repo, {super.key});
  final String family;
  final Profile partner;
  final IdentityRepository repo;
  @override
  State<QuestionsPage> createState() => _QuestionsState();
}

class _QuestionsState extends State<QuestionsPage> with WidgetsBindingObserver {
  final draft = TextEditingController();
  final session = IdentityRepository.sessionRevision.value;
  QuestionBoard? board;
  String? relation;
  Timer? timer;
  int epoch = 0;
  int dialogId = 0;
  bool foreground = true, busy = false, confirming = false;
  bool get active =>
      mounted &&
      foreground &&
      session == IdentityRepository.sessionRevision.value;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(clear);
    load();
  }

  @override
  void dispose() {
    timer?.cancel();
    draft.dispose();
    IdentityRepository.sessionRevision.removeListener(clear);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void clear() {
    dialogId++;
    epoch++;
    timer?.cancel();
    draft.clear();
    setState(() {
      board = null;
      busy = false;
      confirming = false;
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    if (foreground) {
      load();
    } else {
      clear();
    }
  }

  Future<void> load({String? action, bool automatic = false}) async {
    // A manual decision supersedes an in-flight poll. Its response is
    // discarded by the epoch check and the server validates day and relation.
    if (!active || (busy && automatic)) return;
    timer?.cancel();
    final previous = board;
    final answer = action == 'answer' ? draft.text.trim() : '';
    final ticket = ++epoch;
    bool valid() => active && ticket == epoch;
    setState(() {
      busy = true;
      if (!automatic) board = null;
    });
    try {
      final result = await widget.repo
          .authenticated((api, token) async {
            if (!valid()) throw StateError('会话变化');
            final home = (await api.localFamilies(token)).items
                .singleWhere((h) => h.familyId == widget.family);
            final scope = PhotoScope(
              family: home.familyId,
              member: home.member,
            );
            final pair = await api.readWedding(
              HouseholdSelection(familyId: widget.family),
              token,
            );
            if (!valid() ||
                pair.partnerId != widget.partner.yangyangId ||
                (relation != null && relation != pair.relation)) {
              throw StateError('关系变化');
            }
            if (action != null) {
              await api.chooseQuestion(
                QuestionChoice(
                  family: scope.family,
                  member: scope.member,
                  relation: previous!.relation,
                  day: previous.day,
                  action: action,
                  answer: answer,
                ),
                token,
              );
            }
            if (!valid()) throw StateError('会话变化');
            final next = await api.dailyQuestion(scope, token);
            if (next.relation != pair.relation) throw StateError('关系变化');
            if (!valid()) throw StateError('会话变化');
            // Never unlock a newly visible answer from a delayed snapshot alone.
            if (next.peer.isNotEmpty && previous?.peer != next.peer) {
              final verified = await api.dailyQuestion(scope, token);
              if (verified.relation != pair.relation) throw StateError('关系变化');
              return verified;
            }
            return next;
          })
          .timeout(const Duration(seconds: 4));
      if (!valid()) return;
      relation = result.relation;
      if (result.day != previous?.day ||
          result.skipped ||
          result.mine.isNotEmpty) {
        draft.clear();
      }
      setState(() {
        board = result;
        busy = false;
      });
      timer = Timer(const Duration(seconds: 5), () => load(automatic: true));
    } catch (_) {
      if (valid()) clear();
    }
  }

  Future<void> choose(bool skip) async {
    if (board == null || confirming || !active) return;
    if (!skip && (draft.text.trim().isEmpty || draft.text.runes.length > 300)) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('请填写 1 至 300 字')));
      return;
    }
    final prior = board!;
    final decision = ++dialogId;
    confirming = true;
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(skip ? '跳过今天的问答？' : '提交今天的回答？'),
        content: Text(
          skip
              ? '今天不能再回答。已提交的回答会撤回，双方都不能再看彼此的回答。'
              : '提交后不能修改。双方都提交后，今天可以互看。你仍可撤回并跳过。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: Text(skip ? '确认跳过' : '确认提交'),
          ),
        ],
      ),
    );
    if (!active || !confirming || decision != dialogId) return;
    confirming = false;
    if (yes == true &&
        prior.day == board?.day &&
        prior.mine == board?.mine &&
        !board!.skipped) {
      await load(action: skip ? 'skip' : 'answer');
    }
  }

  @override
  Widget build(BuildContext context) {
    final b = board;
    return Scaffold(
      appBar: AppBar(title: const Text('双人问答')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            if (b == null)
              Text(busy ? '正在核对伴侣权限' : '回答已隐藏，请联网核对账号与伴侣关系。')
            else ...[
              Text(
                '我和${widget.partner.nickname} · ${b.day}',
                style: Leaf.title,
              ),
              const SizedBox(height: 12),
              Text(b.prompt, style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 12),
              const Text('每天一道题，北京时间零点更新。只有两人都提交后，才能看到彼此的回答。'),
              const SizedBox(height: 20),
              if (b.skipped)
                const Text('今天已跳过')
              else ...[
                if (b.mine.isEmpty) ...[
                  TextField(
                    controller: draft,
                    minLines: 2,
                    maxLines: 5,
                    maxLength: 300,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: const InputDecoration(labelText: '我的回答'),
                  ),
                  FilledButton(
                    onPressed: () => choose(false),
                    child: const Text('自愿提交'),
                  ),
                ] else ...[
                  const Text('我的回答'),
                  Text(b.mine, style: Leaf.title),
                  const SizedBox(height: 16),
                  if (b.peer.isNotEmpty) ...[
                    const Text('伴侣的回答'),
                    Text(b.peer, style: Leaf.title),
                  ] else
                    const Text('已提交，双方都回答后可互看。'),
                ],
                TextButton(
                  onPressed: () => choose(true),
                  child: Text(b.mine.isEmpty ? '跳过今天' : '撤回并跳过今天'),
                ),
              ],
            ],
            TextButton(
              onPressed: active && !busy ? () => load() : null,
              child: const Text('刷新问答'),
            ),
          ],
        ),
      ),
    );
  }
}

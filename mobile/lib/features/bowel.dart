import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../api/client.g.dart';
import '../api/transport.dart';
import 'identity/data/identity_repository.dart';

class BowelPage extends StatefulWidget {
  const BowelPage(this.repo, this.target, this.label, {super.key});
  final IdentityRepository repo;
  final String target, label;

  @override
  State<BowelPage> createState() => _BowelState();
}

class _BowelState extends State<BowelPage> with WidgetsBindingObserver {
  final time = TextEditingController(), note = TextEditingController();
  final revision = IdentityRepository.sessionRevision.value;
  final scope = IdentityRepository.receiptScope.value;
  BowelRequest? draft;
  List<BowelEntry> history = [];
  bool busy = false, closed = false, verified = false, offline = false;
  String message = '';
  bool get live =>
      mounted &&
      !closed &&
      revision == IdentityRepository.sessionRevision.value &&
      scope == IdentityRepository.receiptScope.value;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(close);
    IdentityRepository.receiptScope.addListener(close);
    run();
  }

  void close() {
    if (!mounted || closed) return;
    setState(() => closed = true);
    if (ModalRoute.of(context)?.isCurrent ?? false) Navigator.pop(context);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) close();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(close);
    IdentityRepository.receiptScope.removeListener(close);
    time.dispose();
    note.dispose();
    super.dispose();
  }

  int generation = 0;
  Future<void> run({
    int? origin,
    bool localOnly = false,
    bool save = false,
    bool discard = false,
  }) async {
    if (!live || busy || (origin != null && origin != generation)) return;
    generation++;
    setState(() {
      busy = true;
      message = '';
    });
    final repo = widget.repo, target = widget.target;
    try {
      if (save && draft == null) {
        final raw = time.text.trim(), now = DateTime.now();
        final at = raw.isEmpty ? now : DateTime.tryParse(raw);
        if (at == null ||
            at.isAfter(now) ||
            (raw.isNotEmpty && at.toString().split('.').first != raw)) {
          message = '请核对实际日期和时间，不能晚于现在';
          return;
        }
        if (note.text.runes.length > 200) {
          message = '备注最多 200 字';
          return;
        }
        final body = BowelRequest(
          target: target,
          occurred: at.toUtc().toIso8601String(),
          note: note.text.trim(),
          requestId: const Uuid().v4(),
        );
        await repo.bowelDraft(target, revision, save: body);
        if (!live) return;
        draft = body;
        time.clear();
        note.clear();
      }
      if (localOnly) {
        message = '已暂存，刷新核权后可提交';
        return;
      }
      await repo.authenticated((api, token) async {
        if (!live) return;
        final state = await api.bowelHistory(FeedScope(target: target), token);
        if (!live) return;
        history = state.items;
        verified = true;
        offline = false;
        final saved = await repo.bowelDraft(target, revision);
        if (!live) return;
        if (!(save || discard)) {
          draft = saved;
          return;
        }
        final body = draft;
        if (body == null || body.requestId != saved?.requestId) {
          throw const ApiFailure('draft_changed');
        }
        if (save) {
          history = (await api.bowelRecord(body, token)).items;
          if (!live) return;
        }
        await repo.bowelDraft(target, revision, remove: body.requestId);
        draft = null;
        message = save ? '已记录排便' : '已清除本机草稿';
      });
    } catch (e) {
      if (!live) return;
      verified = false;
      history = [];
      time.clear();
      note.clear();
      offline = e is ApiFailure && e.code == 'network';
      message = offline
          ? (draft == null ? '离线，仅可暂存' : '已暂存，联网后核权重试')
          : '无法核实权限或记录，请刷新核对';
    } finally {
      if (live) setState(() => busy = false);
    }
  }

  String local(String value) =>
      DateTime.parse(value).toLocal().toString().split('.').first;
  @override
  Widget build(BuildContext context) {
    final origin = generation, localOnly = offline;
    if (!live) return const SizedBox.shrink();
    return Scaffold(
      appBar: AppBar(
        leading: TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('返回'),
        ),
        title: const Text('排便记录'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(widget.label),
          Text(widget.target == 'self' ? '仅本人可见' : '同家有效代管人可见，包括备注'),
          if (busy)
            const LinearProgressIndicator()
          else ...[
            Text(message),
            OutlinedButton(
              onPressed: () => run(origin: origin),
              child: const Text('刷新核权'),
            ),
            if (draft == null && (verified || offline)) ...[
              TextField(
                controller: time,
                decoration: const InputDecoration(
                  labelText: '实际时间（留空为现在）',
                  hintText: 'YYYY-MM-DD HH:mm:ss',
                ),
              ),
              TextField(
                controller: note,
                maxLength: 200,
                decoration: const InputDecoration(labelText: '备注（可选）'),
              ),
              FilledButton(
                onPressed: () =>
                    run(origin: origin, localOnly: localOnly, save: true),
                child: Text(offline ? '暂存草稿' : '确认记录排便'),
              ),
            ],
            if (verified) ...[
              if (draft != null) ...[
                Text('待核验草稿 · ${local(draft!.occurred)} ${draft!.note}'),
                FilledButton(
                  onPressed: () =>
                      run(origin: origin, localOnly: localOnly, save: true),
                  child: const Text('重试原记录'),
                ),
                TextButton(
                  onPressed: () => run(origin: origin, discard: true),
                  child: const Text('清除草稿（不删除已提交记录）'),
                ),
              ],
              Text('排便历史 · ${history.length} 次'),
              for (final row in history)
                ListTile(
                  title: Text('${local(row.occurred)} · ${row.author}'),
                  subtitle: row.note.isEmpty ? null : Text(row.note),
                ),
            ],
          ],
        ],
      ),
    );
  }
}

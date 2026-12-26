import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';

import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../api/client.g.dart';
import 'identity/data/identity_repository.dart';

const _png = 'data:image/png;base64,';

Future<XFile?> _pick() => openFile(
  acceptedTypeGroups: [
    const XTypeGroup(
      label: 'PNG',
      extensions: ['png'],
      uniformTypeIdentifiers: ['public.png'],
    ),
  ],
);

class EnrollmentLink extends StatelessWidget {
  const EnrollmentLink(this.repo, this.owner, {super.key, this.pick = _pick});
  final IdentityRepository repo;
  final String owner;
  final Future<XFile?> Function() pick;
  @override
  Widget build(BuildContext context) => ListTile(
    leading: const Icon(Icons.fact_check),
    title: const Text('入园资料清单'),
    subtitle: const Text('分项保管，仅向指定人开放单份凭证'),
    onTap: () => Navigator.push(
      context,
      MaterialPageRoute<void>(builder: (_) => _Page(repo, owner, pick)),
    ),
  );
}

class _Page extends StatefulWidget {
  const _Page(this.repo, this.owner, this.pick);
  final IdentityRepository repo;
  final String owner;
  final Future<XFile?> Function() pick;
  @override
  State<_Page> createState() => _State();
}

class _State extends State<_Page> with WidgetsBindingObserver {
  List<EnrollmentItem> rows = [];
  List<CareOption> options = [];
  final draft = TextEditingController();
  List<EnrollmentChild> children = [];
  String kind = '体检', child = '', message = '正在核对…';
  (String, int, String, String)? preview;
  String request = const Uuid().v4();
  int epoch = 0;
  bool writing = false;
  bool busy = false, visible = true, ended = false;
  late final Timer timer;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(end);
    sync();
    timer = Timer.periodic(const Duration(seconds: 3), (_) {
      if (!busy && visible && !ended) sync();
    });
  }

  void end() {
    ended = true;
    draft.clear();
    image = null;
    clear();
  }

  void clear() {
    epoch++;
    setState(() {
      preview = null;
      children = [];
      rows = [];
      options = [];
      busy = false;
      message = ended ? '账号已变化，请返回' : '等待联网核对';
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    visible = state == AppLifecycleState.resumed;
    clear();
    if (visible && !ended) sync();
  }

  @override
  void dispose() {
    timer.cancel();
    IdentityRepository.sessionRevision.removeListener(end);
    WidgetsBinding.instance.removeObserver(this);
    draft.dispose();
    super.dispose();
  }

  Future<void> sync([EnrollmentRequest? change]) async {
    if ((busy && (change == null || writing)) || ended || !visible) return;
    writing = change != null;
    final id = ++epoch;
    busy = true;
    final session = IdentityRepository.sessionRevision.value;
    bool valid() =>
        mounted &&
        visible &&
        !ended &&
        epoch == id &&
        session == IdentityRepository.sessionRevision.value;
    try {
      final result = await widget.repo
          .authenticatedOwner(widget.owner, (api, t) async {
            final opts = await api.careOptions(t);
            if (!valid()) throw StateError('页面已失效');
            if (change != null &&
                (await widget.repo.diaryOwner() != widget.owner || !valid())) {
              throw StateError('账号已变化');
            }
            final list = change == null
                ? await api.enrollment(t)
                : await api.changeEnrollment(change, t);
            return (opts.items, list);
          })
          .timeout(const Duration(seconds: 4));
      if (!mounted || id != epoch) return;
      setState(() {
        options = result.$1;
        rows = result.$2.items;
        children = result.$2.children;
        if (change != null ||
            !rows.any((r) => targets(r).any((t) => matches(r, t)))) {
          preview = null;
        }
        if (!children.any((c) => c.authorizationRef == child)) {
          child = '';
          draft.clear();
          image = null;
        }
        message = '';
        if (rows.any((r) => r.requestId == request && r.mine)) {
          draft.clear();
          image = null;
          request = const Uuid().v4();
        }
      });
    } catch (_) {
      if (mounted && id == epoch) {
        setState(() {
          preview = null;
          children = [];
          rows = [];
          options = [];
          message = '无法核对或资料已变化，请联网刷新';
        });
      }
    } finally {
      if (id == epoch) {
        // timeout 不会取消底层候选人请求，禁止迟到的回调继续发送。
        epoch++;
        busy = false;
      }
    }
  }

  Iterable<CareRecipient> targets(EnrollmentItem row) => options
      .where((o) => o.familyId == row.familyId && o.childRef == row.childRef)
      .expand((o) => o.recipients);
  bool matches(EnrollmentItem r, CareRecipient t) =>
      preview == (r.requestId, r.revision, t.memberRef, t.yangyangId);
  void change(EnrollmentItem r, [CareRecipient? t]) {
    if (t != null && !matches(r, t)) return;
    setState(() => preview = null);
    sync(
      EnrollmentRequest(
        requestId: r.requestId,
        familyId: r.familyId,
        childRef: r.childRef,
        authorizationRef: r.authorizationRef,
        action: t == null ? 'revoke' : 'share',
        revision: r.revision,
        recipientRef: t?.memberRef ?? '',
      ),
    );
  }

  String? image;
  Future<void> choose() async {
    final before = request;
    final account = IdentityRepository.sessionRevision.value;
    bool valid() =>
        mounted &&
        !ended &&
        account == IdentityRepository.sessionRevision.value &&
        request == before;
    try {
      final file = await widget.pick();
      if (file == null || !valid()) return;
      if (await file.length() > 1048576) throw const FormatException();
      final bytes = await file.readAsBytes();
      if (bytes.length < 24 ||
          base64Encode(bytes.sublist(0, 8)) != 'iVBORw0KGgo=' ||
          bytes.buffer.asByteData(bytes.offsetInBytes).getUint32(16) *
                  bytes.buffer.asByteData(bytes.offsetInBytes).getUint32(20) >
              4000000) {
        throw const FormatException();
      }
      if (valid()) {
        setState(() {
          draft.clear();
          image = _png + base64Encode(bytes);
          request = const Uuid().v4();
          preview = null;
        });
      }
    } catch (_) {
      if (mounted && valid()) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('请选择不超过 1 MiB、400 万像素的静态 PNG')),
        );
      }
    }
  }

  Widget card(EnrollmentItem r) {
    final family = children
        .where((c) => c.authorizationRef == r.authorizationRef)
        .firstOrNull;
    final choices = targets(r);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${family == null ? "收到的凭证" : label(family)} · ${r.child} · ${r.kind}',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            if (r.content.startsWith(_png))
              _Proof(r.content)
            else
              Text(r.content),
            if (r.mine && r.reader.isNotEmpty) ...[
              Text('查看人 · ${r.reader}'),
              TextButton(
                onPressed: writing && busy ? null : () => change(r),
                child: const Text('撤回授权'),
              ),
            ] else if (r.mine && ['体检', '接种凭证'].contains(r.kind)) ...[
              if (choices.isEmpty) const Text('暂无已确认的长辈，仅自己可见'),
              for (final t in choices)
                if (matches(r, t)) ...[
                  const Divider(),
                  Text(
                    '单项预览 · ${r.child}的${r.kind}（上方原文或图片）\n仅限 ${t.nickname} · ${t.yangyangId} 查看。撤回无法收回已看过的内容。',
                  ),
                  Wrap(
                    children: [
                      TextButton(
                        onPressed: () => setState(() => preview = null),
                        child: const Text('取消预览'),
                      ),
                      FilledButton(
                        onPressed: writing && busy ? null : () => change(r, t),
                        child: const Text('授权并发送这一项'),
                      ),
                    ],
                  ),
                ] else
                  TextButton(
                    onPressed: () => setState(
                      () => preview = (
                        r.requestId,
                        r.revision,
                        t.memberRef,
                        t.yangyangId,
                      ),
                    ),
                    child: Text('预览给 ${t.nickname} · ${t.yangyangId}'),
                  ),
            ],
          ],
        ),
      ),
    );
  }

  String label(EnrollmentChild c) =>
      '${c.familyName} · ${c.familyId.substring(0, 6)} · 孩子${c.childNumber}';
  @override
  Widget build(BuildContext context) {
    final selected = children
        .where((c) => c.authorizationRef == child)
        .firstOrNull;
    return Scaffold(
      appBar: AppBar(
        title: const Text('入园资料清单'),
        actions: [
          IconButton(
            onPressed: () => sync(),
            icon: const Icon(Icons.refresh),
            tooltip: '刷新',
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (message.isNotEmpty) Text(message),
            if (children.isNotEmpty) ...[
              const Text(
                '主要代管人可录入文字或单张静态 PNG（去除图片元数据），每项分别保存。仅体检和接种凭证可单独授权，与接送无关。',
              ),
              for (final c in children)
                ChoiceChip(
                  label: Text('${label(c)} · ${c.childName}'),
                  selected: c == selected,
                  onSelected: (_) => setState(() {
                    child = c.authorizationRef;
                    draft.clear();
                    image = null;
                    request = const Uuid().v4();
                    preview = null;
                  }),
                ),
              if (selected != null) ...[
                Wrap(
                  spacing: 6,
                  children: [
                    for (final k in ['体检', '接种凭证', '应交材料', '截止日'])
                      ChoiceChip(
                        label: Text(k),
                        selected: k == kind,
                        onSelected: (_) => setState(() {
                          kind = k;
                          draft.clear();
                          image = null;
                          request = const Uuid().v4();
                          preview = null;
                        }),
                      ),
                  ],
                ),
                if (kind == '体检' || kind == '接种凭证') ...[
                  if (image != null) _Proof(image!),
                  TextButton(
                    onPressed: image == null
                        ? choose
                        : () => setState(() {
                            image = null;
                            request = const Uuid().v4();
                          }),
                    child: Text(
                      image == null ? '选择凭证图片 · PNG ≤ 1 MiB' : '移除图片',
                    ),
                  ),
                ],
                if (image == null)
                  TextField(
                    controller: draft,
                    maxLength: 500,
                    maxLines: 3,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: InputDecoration(
                      labelText: kind == '截止日' ? '截止日 YYYY-MM-DD' : '填写$kind',
                    ),
                    onChanged: (_) => setState(() {
                      request = const Uuid().v4();
                      preview = null;
                    }),
                  ),
                FilledButton(
                  onPressed:
                      writing && busy ||
                          (image == null &&
                              (draft.text.trim().isEmpty ||
                                  draft.text.trim().startsWith(_png)))
                      ? null
                      : () {
                          if (kind == '截止日' &&
                              DateTime.tryParse(draft.text.trim())
                                      ?.toIso8601String()
                                      .split('T')
                                      .first !=
                                  draft.text.trim()) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('请填写有效日期 YYYY-MM-DD'),
                              ),
                            );
                            return;
                          }
                          sync(
                            EnrollmentRequest(
                              requestId: request,
                              authorizationRef: child,
                              childRef: selected.childRef,
                              familyId: selected.familyId,
                              kind: kind,
                              content: image ?? draft.text,
                            ),
                          );
                        },
                  child: const Text('仅自己保存'),
                ),
              ],
              const Divider(),
            ],
            if (rows.isEmpty && message.isEmpty) const Text('暂无可见资料'),
            for (final r in rows) card(r),
          ],
        ),
      ),
    );
  }
}

// 私密凭证不进入 Flutter 全局图片缓存。
class _Proof extends StatefulWidget {
  const _Proof(this.value);
  final String value;
  @override
  State<_Proof> createState() => _ProofState();
}

class _ProofState extends State<_Proof> {
  ui.Image? decoded;
  bool failed = false;
  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void didUpdateWidget(_Proof old) {
    super.didUpdateWidget(old);
    if (old.value != widget.value) {
      decoded?.dispose();
      decoded = null;
      failed = false;
      load();
    }
  }

  Future<void> load() async {
    final value = widget.value;
    try {
      final codec = await ui.instantiateImageCodec(
        base64Decode(value.substring(_png.length)),
      );
      try {
        final frame = await codec.getNextFrame();
        if (!mounted || widget.value != value) {
          frame.image.dispose();
          return;
        }
        setState(() => decoded = frame.image);
      } finally {
        codec.dispose();
      }
    } catch (_) {
      if (mounted && value == widget.value) setState(() => failed = true);
    }
  }

  @override
  void dispose() {
    decoded?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => decoded == null
      ? Text(failed ? '图片无法读取' : '读取凭证…')
      : InteractiveViewer(
          child: RawImage(image: decoded, fit: BoxFit.contain),
        );
}

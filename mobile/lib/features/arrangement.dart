import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'diary_store.dart';
import 'identity/data/identity_repository.dart';

class ArrangementPage extends StatefulWidget {
  const ArrangementPage(this.repo, this.owner, this.child, {super.key});
  final IdentityRepository repo;
  final String owner;
  final LetterChild? child;
  @override
  State<ArrangementPage> createState() => _ArrangementState();
}

class _ArrangementState extends State<ArrangementPage>
    with WidgetsBindingObserver {
  final revision = IdentityRepository.sessionRevision.value;
  final scope = IdentityRepository.receiptScope.value;

  List<ClinicEvent> snapshot = [];
  final region = TextEditingController();
  final place = TextEditingController(),
      proof = TextEditingController(),
      day = TextEditingController(),
      source = TextEditingController();
  String area = '东城', state = '预约', message = '';
  ClinicBook? book;
  Timer? timer;
  bool busy = false, foreground = true;
  int epoch = 0;
  bool get live =>
      mounted &&
      foreground &&
      revision == IdentityRepository.sessionRevision.value &&
      scope == IdentityRepository.receiptScope.value;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(lock);
    IdentityRepository.receiptScope.addListener(lock);
    timer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (!live || busy || book == null) return;
      final ticket = epoch;
      authorized()
          .timeout(const Duration(seconds: 5))
          .catchError((Object _) => false)
          .then((ok) {
            if (!ok && live && epoch == ticket) lock();
          });
    });
    refresh();
  }

  @override
  void didUpdateWidget(ArrangementPage old) {
    super.didUpdateWidget(old);
    if (old.owner != widget.owner ||
        old.child != widget.child ||
        old.repo != widget.repo) {
      lock();
      refresh();
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(lock);
    IdentityRepository.receiptScope.removeListener(lock);

    for (final c in [region, place, proof, day, source]) {
      c.dispose();
    }
    super.dispose();
  }

  void clear() {
    for (final c in [region, place, proof, day, source]) {
      c.clear();
    }
    snapshot = [];
    state = '预约';
    message = '';
  }

  void lock() {
    epoch++;
    setState(() {
      book = null;
      busy = false;
      area = '东城';
      clear();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState value) {
    foreground = value == AppLifecycleState.resumed;
    if (foreground) {
      refresh();
    } else {
      lock();
    }
  }

  Future<bool> authorized() async {
    final child = widget.child;
    if (child == null) {
      return await widget.repo.authenticatedOwner(
        widget.owner,
        (api, t) async => (await api.myProfile(t)).yangyangId == widget.owner,
      );
    }
    return (await widget.repo.letterChildren(
      widget.owner,
      revision,
    )).contains(child);
  }

  Future<void> refresh({ClinicEvent? event, bool? star}) async {
    if (!live || busy) return;
    final id = ++epoch;
    bool valid() => live && epoch == id;
    Future<bool> verify() async =>
        valid() &&
        await authorized().timeout(const Duration(seconds: 5)) &&
        valid();
    setState(() => busy = true);
    try {
      final result = await clinicBook(
        widget.owner,
        widget.child?.target ?? 'self',
        verify,
        expected: event == null ? 0 : snapshot.where(event.matches).length,
        event: event,
        area: star == null ? null : area,
        favorite: star ?? false,
      );
      if (!valid()) return;
      book = result;
      if (event != null) {
        clear();
        message = '已记在本机';
      }
    } on FormatException catch (e) {
      if (valid()) message = e.message;
    } catch (_) {
      if (valid()) lock();
    } finally {
      if (valid()) setState(() => busy = false);
    }
  }

  Widget field(String label, TextEditingController c) => TextField(
    controller: c,
    enabled: !busy,
    maxLength: 150,
    decoration: InputDecoration(labelText: label),
  );
  @override
  Widget build(BuildContext context) {
    final data = book;
    final url =
        'https://www.bjcdc.org/cdcmodule/zxfw/qscg/2022/${clinicDirectories[area]}.shtml';
    return Scaffold(
      appBar: AppBar(title: const Text('门诊与疫苗安排')),
      body: !live || data == null
          ? Center(
              child: TextButton(
                onPressed: busy ? null : () => refresh(),
                child: Text(busy ? '核验中' : '未能核验权限，联网重试'),
              ),
            )
          : SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${widget.child?.label ?? "本人"} · 仅本机手记，不提交预约，不更新门诊提醒或接种记录',
                  ),
                  const Text('北京疾控 · 预防接种门诊目录'),
                  Wrap(
                    children: [
                      for (final a in clinicDirectories.keys)
                        TextButton(
                          onPressed: busy
                              ? null
                              : () {
                                  if (area != a) {
                                    setState(() {
                                      clear();
                                      area = a;
                                    });
                                  }
                                },
                          child: Text(
                            '${data.stars.contains(a) ? "★ " : ""}北京$a区',
                          ),
                        ),
                    ],
                  ),
                  Wrap(
                    children: [
                      for (final a
                          in data.events
                              .map((e) => e.area)
                              .toSet()
                              .difference(clinicDirectories.keys.toSet()))
                        TextButton(
                          onPressed: busy
                              ? null
                              : () => setState(() {
                                  clear();
                                  area = a;
                                }),
                          child: Text(a),
                        ),
                    ],
                  ),
                  TextField(
                    controller: region,
                    enabled: !busy,
                    maxLength: 40,
                    decoration: const InputDecoration(labelText: '其他地区（省市区）'),
                  ),
                  TextButton(
                    onPressed: busy
                        ? null
                        : () {
                            final a = region.text.trim();
                            if (a.isNotEmpty) {
                              setState(() {
                                clear();
                                area = a;
                              });
                            }
                          },
                    child: const Text('切换地区'),
                  ),
                  if (!clinicDirectories.containsKey(area))
                    Text('$area · 无预置入口，请自行核实')
                  else ...[
                    Text('$area区 · $url'),
                    Wrap(
                      children: [
                        OutlinedButton(
                          onPressed: busy
                              ? null
                              : () => refresh(star: !data.stars.contains(area)),
                          child: Text(
                            data.stars.contains(area) ? '取消收藏' : '收藏入口',
                          ),
                        ),
                        TextButton(
                          onPressed: () async {
                            await Clipboard.setData(ClipboardData(text: url));
                            if (live && book != null) {
                              setState(() => message = '已复制，请在浏览器打开');
                            }
                          },
                          child: const Text('复制官方链接'),
                        ),
                      ],
                    ),
                  ],
                  const Text('仅记已向门诊或官方平台核实的结果。请勿填写身份信息或扫码密钥。切区清空草稿。'),
                  field('门诊名称', place),
                  field('预约凭证编号或摘要', proof),
                  field('约定日或改期后日期 YYYY-MM-DD', day),
                  field('核实来源，如门诊回电', source),
                  Wrap(
                    children: [
                      for (final s in clinicStates)
                        TextButton(
                          onPressed: busy
                              ? null
                              : () => setState(() => state = s),
                          child: Text(s),
                        ),
                    ],
                  ),
                  FilledButton(
                    onPressed: busy
                        ? null
                        : () => refresh(
                            event: ClinicEvent(
                              area,
                              place.text.trim(),
                              proof.text.trim(),
                              day.text.trim(),
                              state,
                              source.text.trim(),
                            ),
                          ),
                    child: Text('已核实，记录$state'),
                  ),
                  Text(message),
                  Text('$area · 核对历史（最新在前）'),
                  for (final e in data.events.where((e) => e.area == area)) ...[
                    const Divider(),
                    Text(
                      '${e.state} · ${e.day} · ${e.place}\n凭证 ${e.proof} · 来源 ${e.source}\n记录于 ${e.saved.substring(0, 16).replaceFirst("T", " ")}',
                    ),
                    if (data.events.firstWhere(e.matches) == e &&
                        !['取消', '到场'].contains(e.state))
                      OutlinedButton(
                        onPressed: busy
                            ? null
                            : () => setState(() {
                                clear();
                                snapshot = List.of(data.events);
                                place.text = e.place;
                                proof.text = e.proof;
                                day.text = e.day;
                                message = '请重新核实来源并选择状态';
                              }),
                        child: Text('沿用凭证 ${e.proof}'),
                      ),
                  ],
                ],
              ),
            ),
    );
  }
}

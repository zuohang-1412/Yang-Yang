import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/services.dart' show Clipboard, ClipboardData;

import '../../diary.dart'
    show photoDigest, syncPreview, verifyPhotoFile, eligiblePhoto;
import '../../diary_store.dart' show diaryRows;

import '../../offline_record.dart' show decodePhoto;

import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../../../app/design.dart';
import '../../identity/data/identity_repository.dart';

class MonthlyPage extends StatefulWidget {
  const MonthlyPage(this.family, this.partner, this.repo, {super.key});
  final String family;
  final Profile partner;
  final IdentityRepository repo;
  @override
  State<MonthlyPage> createState() => _MonthlyState();
}

class _MonthlyState extends State<MonthlyPage> with WidgetsBindingObserver {
  final session = IdentityRepository.sessionRevision.value;
  MonthlyBoard? board;
  String? relation;
  Timer? timer;
  int epoch = 0;

  bool foreground = true, busy = false;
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
    image?.dispose();
    IdentityRepository.sessionRevision.removeListener(clear);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void clear() {
    epoch++;
    timer?.cancel();
    forget();
    setState(() {
      board = null;
      busy = false;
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

  DateTime month = DateTime.now().toUtc().add(const Duration(hours: 8));
  String get keyMonth => month.toIso8601String().substring(0, 7);
  bool preview = false;
  String? opened;
  ui.Image? image;
  String notice = '';
  void forget() {
    opened = null;
    image?.dispose();
    image = null;
    notice = '';
  }

  Future<ui.Image> inspect(
    ApiClient api,
    String token,
    PhotoScope scope,
    MonthlyItem item,
    bool Function() valid,
  ) async {
    final parts = item.source.split('/');
    final photos = await api.coupleBoard(scope, token);
    final info = photos.items.singleWhere(
      (i) =>
          i.asset == parts[2] &&
          i.version.toString() == parts[3] &&
          i.digest == parts[4],
    );
    if (!valid()) throw StateError('会话变化');
    if (info.sender == scope.member) {
      final owner = await widget.repo.diaryOwner();
      if (owner != null) {
        for (final row in await diaryRows(owner)) {
          if (!valid()) throw StateError('会话变化');
          if (!eligiblePhoto(row, owner, scope.family)) continue;
          final bytes = await syncPreview(base64Decode(row['photo'] as String));
          if (photoDigest(bytes) == info.digest) {
            return decodePhoto(bytes, preview: true);
          }
        }
      }
      throw StateError('本机没有对应的合影');
    }
    final file = await api.readCouple(
      PhotoRead(
        family: scope.family,
        member: scope.member,
        asset: info.asset,
        version: info.version,
        kind: 'preview',
      ),
      token,
    );
    await verifyPhotoFile(file, info, false);
    return decodePhoto(base64Decode(file.data), preview: true);
  }

  Future<void> load({
    String action = 'list',
    MonthlyItem? item,
    bool automatic = false,
  }) async {
    if (!active || (busy && automatic)) return;
    timer?.cancel();
    final ticket = ++epoch;
    final monthKey = keyMonth;
    bool valid() => active && epoch == ticket;
    final previous = board;
    final mode = automatic && preview ? 'preview' : action;
    setState(() {
      busy = true;
      if (!automatic) {
        board = null;
        forget();
      }
    });
    ui.Image? next;
    try {
      final result = await widget.repo
          .authenticated((api, token) async {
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
            Future<MonthlyBoard> fetch(String op) {
              if (!valid()) throw StateError('会话变化');
              return api.monthlyReport(
                MonthlyRequest(
                  family: scope.family,
                  member: scope.member,
                  relation: pair.relation,
                  month: monthKey,
                  action: op,
                  source: item?.source ?? '',
                  revision: item?.revision ?? 0,
                ),
                token,
              );
            }

            if (mode == 'inspect') {
              final loaded = await inspect(api, token, scope, item!, valid);
              if (!valid()) {
                loaded.dispose();
                throw StateError('会话变化');
              }
              next = loaded;
            }
            if (mode == 'agree' || mode == 'cancel') await fetch(mode);
            final read = mode == 'export' || mode == 'preview'
                ? 'preview'
                : 'list';
            // Recheck after a delayed export response, before writing to the OS.
            final first = await fetch(mode == 'export' ? 'export' : read);
            final checked = await fetch(read);
            if (!valid() || checked.month != monthKey) throw StateError('过期');
            relation = pair.relation;
            if (mode == 'export' &&
                (!sameReport(first, checked) ||
                    previous == null ||
                    !sameReport(previous, checked))) {
              notice = '收录有变化，请重新核对后导出。';
            } else if (mode == 'export' && checked.items.isNotEmpty) {
              await Clipboard.setData(ClipboardData(text: reportText(checked)));
              if (valid()) notice = '月报文字已复制';
            }
            return checked;
          })
          .timeout(const Duration(seconds: 6));
      if (!valid()) return;
      setState(() {
        preview = mode == 'preview' || mode == 'export';
        board = result;
        busy = false;
        if (next != null) {
          image = next;
          next = null;
          opened = item!.source;
        }
        if (!result.items.any((i) => i.source == opened) && opened != null) {
          forget();
        }
      });
      timer = Timer(const Duration(seconds: 4), () => load(automatic: true));
    } catch (_) {
      if (valid()) {
        clear();
        if (mode == 'inspect') {
          setState(() => notice = '无法核对合影。发送方需在本机保留原日记，接收方需使用获准设备。');
        }
      }
    } finally {
      next?.dispose();
    }
  }

  bool sameReport(MonthlyBoard a, MonthlyBoard b) =>
      reportText(a) == reportText(b) &&
      a.items.map((i) => i.source).join('\n') ==
          b.items.map((i) => i.source).join('\n');

  String reportText(MonthlyBoard b) {
    int count(String type) =>
        b.items.where((i) => i.source.contains('/$type/')).length;
    return [
      '两人月报 · ${b.month}',
      '心愿 ${count("wish")} · 问答 ${count("question")} · 合影 ${count("photo")}',
      ...b.items.map((i) => i.label),
    ].join('\n');
  }

  void move(int offset) {
    month = DateTime.utc(month.year, month.month + offset);
    load();
  }

  @override
  Widget build(BuildContext context) {
    final b = board;
    return Scaffold(
      appBar: AppBar(title: const Text('两人月报')),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('我和${widget.partner.nickname}', style: Leaf.title),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  TextButton(
                    onPressed: busy ? null : () => move(-1),
                    child: const Text('上个月'),
                  ),
                  Text(keyMonth),
                  TextButton(
                    onPressed: busy ? null : () => move(1),
                    child: const Text('下个月'),
                  ),
                ],
              ),
              const Text(
                '按北京时间统计。双方逐项同意后，可预览和导出心愿标题、作答日期与题目、合影分享事件。不会收录回答正文或图片。问答须当天一起同意。',
              ),
              const Text('任一方取消后不再收录。导出会复制到系统剪贴板，可能同步到其他设备，已保存或转发的副本无法收回。'),
              if (notice.isNotEmpty) Text(notice),
              if (b == null)
                Text(busy ? '正在核对伴侣权限' : '内容已隐藏，请联网核对账号与伴侣关系。')
              else if (preview) ...[
                if (b.items.isEmpty)
                  const Text('本月还没有双方同意的内容')
                else ...[
                  Text(reportText(b)),
                  FilledButton(
                    onPressed: busy ? null : () => load(action: 'export'),
                    child: const Text('复制导出月报文字'),
                  ),
                ],
                TextButton(
                  onPressed: busy ? null : () => load(),
                  child: const Text('管理收录'),
                ),
              ] else ...[
                FilledButton(
                  onPressed: busy ? null : () => load(action: 'preview'),
                  child: const Text('预览月报'),
                ),
                if (b.items.isEmpty) const Text('本月暂无可选内容'),
                for (final i in b.items) ...[
                  const Divider(),
                  Text(i.label),
                  Text(
                    i.included
                        ? '双方已同意'
                        : i.mine
                        ? '我已同意，尚未收录'
                        : '未收录',
                  ),
                  if (i.source.contains('/photo/')) ...[
                    if (opened == i.source)
                      RawImage(image: image, height: 150, fit: BoxFit.contain),
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => load(action: 'inspect', item: i),
                      child: const Text('核对这张合影'),
                    ),
                  ],
                  if (i.mine)
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => load(action: 'cancel', item: i),
                      child: const Text('取消收录'),
                    )
                  else
                    Wrap(
                      children: [
                        TextButton(
                          onPressed:
                              busy ||
                                  i.source.contains('/photo/') &&
                                      opened != i.source
                              ? null
                              : () => load(action: 'agree', item: i),
                          child: const Text('同意收录此项'),
                        ),
                        TextButton(
                          onPressed: busy
                              ? null
                              : () => load(action: 'cancel', item: i),
                          child: const Text('不收录'),
                        ),
                      ],
                    ),
                ],
              ],
              TextButton(
                onPressed: busy ? null : () => load(),
                child: const Text('刷新月报'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

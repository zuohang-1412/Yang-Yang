import 'group_purchase.dart';
import 'ledger.dart' show Posting, Ledger, SaleHistory, dayNumber;
import 'inventory_batch.dart' show unitCents;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:uuid/uuid.dart';

import 'package:crypto/crypto.dart';

import 'plan.dart';
import 'shortlist.dart';
import 'formula_label.dart';
import 'stroller.dart';
import 'chat_service.dart';
import 'system_sample.dart';
import 'exercise_review.dart';
import 'diary_store.dart';
import 'identity/data/identity_repository.dart';

part 'shortlist_panel.dart';
part 'formula_label_panel.dart';
part 'stroller_panel.dart';
part 'group_panel.dart';
part 'after_sales_panel.dart';
part 'menu_panel.dart';
part 'nutrition_panel.dart';
part 'body_rest_panel.dart';
part 'exercise_panel.dart';
part 'exercise_review_panel.dart';
part 'personal_care_panel.dart';

const goods =
    '纸巾 洗衣液 洗洁精 牙膏 牙刷 毛巾 垃圾袋 洗发水 香皂 水杯 雨伞 拖鞋 袜子 咖啡 茶叶 牛奶 鸡蛋 大米 面粉 食用油 苹果 香蕉 面包 矿泉水 电池 灯泡 笔记本 '
    '洗衣粉 洗衣皂 柔顺剂 洗手液 抽纸 卷纸 卫生纸 厨房纸 保鲜膜 保鲜袋 拖把 海绵 抹布 沐浴露 护发素 洗面奶 剃须刀 口罩 衣架 水壶 充电线 '
    '橄榄油 花生油 菜籽油 玉米油 酱油 醋 盐 食盐 白糖 糖 米 面条 燕麦 饼干 巧克力 坚果 酸奶 豆浆 豆腐 绿茶 红茶 苏打水 可乐 '
    '蔬菜 青菜 白菜 生菜 菠菜 西红柿 番茄 黄瓜 胡萝卜 土豆 洋葱 大蒜 姜 葱 玉米 香菇 猪肉 牛肉 鸡肉 鸡胸肉 鱼 虾 水果 草莓 橙子 葡萄 西瓜 梨';
const groups = ['食品', '日用', '其他'];

class ShoppingRow {
  ShoppingRow(this.raw, this.name, this.count);
  final String raw, name;
  final int? count;
  String get title => '采购 · $raw';
  bool get allowed => goods.split(' ').contains(name) && !sensitiveChat(raw);
}

List<ShoppingRow>? shoppingRows(String text) {
  final rows = <ShoppingRow>[];
  for (final line in text.trim().split('\n')) {
    if (line.length > 100) return null;
    final m = RegExp(
      r'^([一-鿿]{1,16})(?: +(本人|伴侣|父亲|母亲))?(?: *([1-9][0-9]{0,7}) *(?:件|袋|包|盒|瓶|箱|个|斤|公斤|千克|克|卷|桶|提|支|本|双|罐|打|条|块|根|张|套|升|杯|份)?(?: +(?:(?:0|[1-9][0-9]{0,6})(?:\.[0-9]{1,2})?元?|待定|未知))?)?$',
    ).firstMatch(line);
    if (m == null || rows.length >= 12) return null;
    rows.add(ShoppingRow(line, m[1]!, int.tryParse(m[3] ?? '')));
  }
  return rows;
}

List<String>? categories(String response, int size) {
  try {
    final data = jsonDecode(response);
    if (data is! List || data.length != size) return null;
    final result = List.filled(size, '');
    for (final pair in data) {
      if (pair is! List ||
          pair.length != 2 ||
          pair[0] is! int ||
          !groups.contains(pair[1])) {
        return null;
      }
      final i = (pair[0] as int) - 1;
      if (i < 0 || i >= size || result[i] != '') return null;
      result[i] = pair[1] as String;
    }
    return result;
  } on FormatException {
    return null;
  }
}

class Shopping extends ConsumerStatefulWidget {
  const Shopping(this.repo, this.owner, {super.key});
  final IdentityRepository repo;
  final String owner;
  @override
  ConsumerState<Shopping> createState() => _ShoppingState();
}

class _ShoppingState extends ConsumerState<Shopping>
    with WidgetsBindingObserver {
  final input = TextEditingController();
  final outbound = <int>{};
  bool choosing = false;
  final selected = <int>{};
  late final ChatConnection chat;
  final revision = IdentityRepository.sessionRevision.value;
  bool get active =>
      mounted && revision == IdentityRepository.sessionRevision.value;
  bool busy = false, saving = false;
  int generation = 0;
  String message = '';
  List<ShoppingRow> rows = [];
  List<String>? labels;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(reset);
    chat =
        ChatConnection(widget.repo, widget.owner, ref.read(chatClientFactory))
          ..foreground = (() =>
              active &&
              WidgetsBinding.instance.lifecycleState ==
                  AppLifecycleState.resumed)
          ..confirmBudget = (notice) async =>
              active && await confirm('月度预算提醒', notice, '继续发送');
  }

  void reset() {
    chat.close();
    input.clear();
    setState(() {
      rows = [];
      labels = null;
      generation++;
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && busy) cancel();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(reset);
    chat.close();
    input.dispose();
    super.dispose();
  }

  void cancel() {
    generation++;
    chat.cancel();
    setState(() {
      busy = false;
      message = '已取消，使用本机清单。已发请求可能计费。';
    });
  }

  Future<bool> confirm(String title, String body, String button) async {
    final id = generation;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => ValueListenableBuilder(
        valueListenable: IdentityRepository.sessionRevision,
        builder: (_, value, child) => AlertDialog(
          scrollable: true,
          title: Text(title),
          content: Text(active ? body : '账号已变化'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('取消'),
            ),
            if (active)
              FilledButton(
                onPressed: () => Navigator.pop(c, true),
                child: Text(button),
              ),
          ],
        ),
      ),
    );
    return active && id == generation && ok == true;
  }

  void prepare(bool external) {
    FocusScope.of(context).unfocus();
    final parsed = shoppingRows(input.text);
    setState(() {
      selected.clear();
      labels = null;
      rows = parsed ?? [];
      message = parsed == null ? '请按示例填写，每行一个商品，最多 12 行。' : '本机清单';
    });
    outbound.clear();
    choosing = false;
    if (parsed == null || !external) return;
    if (!parsed.any((r) => r.allowed)) {
      message = '含非外发范围商品，仅限本机清单。';
      return;
    }
    choosing = true;
    message = '仅勾选允许外发的成人商品。只发送重新编号的品名，其他内容保留在本机。';
  }

  Future<void> preview() async {
    final indices = outbound.toList()..sort();
    choosing = false;
    final id = ++generation;
    bool valid() => active && id == generation;
    setState(() => busy = true);
    try {
      final choice = await chat.load();
      if (!valid()) return;
      if (choice == null || !choice.enabled) {
        throw const ChatIssue('请先在我的助手启用模型。');
      }
      final prompt = [
        '请将成人购物清单按食品、日用、其他归类。仅返回 JSON 数组，每行一次，格式为 [行号,"类别"]，不加其他内容。',
        for (final (i, index) in indices.indexed)
          '${i + 1}. ${rows[index].name}',
      ].join('\n');
      if (!await confirm(
        '本次外发预览',
        '硅基流动 · ${choice.model}\n仅授权发送以下正文，可能计费。请确认均为允许外发的成人购物信息。\n\n$prompt',
        '确认授权并发送',
      )) {
        if (valid()) cancel();
        return;
      }
      final answer = await chat.send(choice.model, prompt, shopping: true);
      if (!valid()) return;
      final result = categories(answer, indices.length);
      if (result != null) {
        labels = List.filled(rows.length, '本机');
        for (final (i, index) in indices.indexed) {
          labels![index] = result[i];
        }
      }
      message = labels == null ? '归类结果不完整或格式错误，使用本机清单。' : '候选分类 · 请逐行核对';
    } catch (e) {
      if (valid()) message = '${e is ChatIssue ? e.message : "整理失败。"} 使用本机清单。';
    } finally {
      if (valid()) setState(() => busy = false);
    }
  }

  Future<void> save() async {
    setState(() => saving = true);
    try {
      final chosen = [
        for (final (i, r) in rows.indexed)
          if (selected.contains(i)) r,
      ];
      final pending = await todoRows(widget.owner);
      if (!active) return;
      final matches = pending.where(
        (t) =>
            t.mine == 0 &&
            t.peer == 0 &&
            chosen.any(
              (r) => RegExp('^采购 · ${r.name}(?: |[0-9])').hasMatch(t.title),
            ),
      );
      if (!await confirm(
        '核对本人采购待办',
        [
          '请核对对象、数量和总金额（元）。仅存本机，不下单。在途提示仅核对本机未完成待办，请另查最新指派。邀请家人须另行确认并等对方接受。',
          if (matches.isNotEmpty) '已有同名在途单，请复核，完全相同的待办不能重复建立。',
          for (final t in matches) t.title,
          '本次勾选',
          for (final r in chosen) r.title,
        ].join('\n'),
        '确认生成本人待办',
      )) {
        return;
      }
      await saveShopping(
        widget.owner,
        [for (final r in chosen) (title: r.title, count: r.count!)],
        () async =>
            active && await widget.repo.diaryOwner() == widget.owner && active,
      );
      if (mounted && active && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context, true);
      }
    } catch (_) {
      if (active) message = '请核对重复行、在途单或账号，未建立新待办。';
    } finally {
      if (active) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('成人购物清单')),
    body: !active
        ? const Text('账号已变化，请重新打开')
        : ListView(
            padding: const EdgeInsets.all(16),
            children: [
              ExpansionTile(
                title: const Text('菜谱和周菜单'),
                children: [
                  _MenuPanel(
                    widget.owner,
                    () async =>
                        active &&
                        await widget.repo.diaryOwner() == widget.owner &&
                        active,
                  ),
                ],
              ),
              ExpansionTile(
                title: const Text('饮食与营养日记'),
                children: [
                  _NutritionPanel(
                    widget.repo,
                    widget.owner,
                    () async =>
                        active &&
                        await widget.repo.diaryOwner() == widget.owner &&
                        active,
                  ),
                ],
              ),
              ExpansionTile(
                title: const Text('身体指标和休息'),
                children: [
                  _BodyRestPanel(
                    widget.repo,
                    widget.owner,
                    () async =>
                        active &&
                        await widget.repo.diaryOwner() == widget.owner &&
                        active,
                  ),
                ],
              ),
              ExpansionTile(
                title: const Text('运动课程与陪伴'),
                children: [
                  _ExercisePanel(
                    widget.repo,
                    widget.owner,
                    () async =>
                        active &&
                        await widget.repo.diaryOwner() == widget.owner &&
                        active,
                  ),
                ],
              ),
              ExpansionTile(
                title: const Text('个人护理与配方'),
                children: [
                  _CarePanel(
                    widget.repo,
                    widget.owner,
                    () async =>
                        active &&
                        await widget.repo.diaryOwner() == widget.owner &&
                        active,
                  ),
                ],
              ),
              ExpansionTile(
                title: const Text('婴儿车使用评价'),
                children: [_Strollers(widget.repo, widget.owner)],
              ),
              ExpansionTile(
                title: const Text('奶粉信息卡'),
                children: [_FormulaLabels(widget.repo, widget.owner)],
              ),
              ExpansionTile(
                title: const Text('家庭候选清单'),
                children: [_Shortlist(widget.repo, widget.owner)],
              ),
              ExpansionTile(
                title: const Text('合购分配'),
                children: [_GroupPanel(widget.repo, widget.owner)],
              ),
              ExpansionTile(
                title: const Text('收货与售后'),
                children: [_SalePanel(widget.repo, widget.owner)],
              ),
              const Text(
                '每行一个品名，最多 12 行。可写「洗衣粉 2 袋」「橄榄油1瓶」或「纸巾 伴侣 2 12.50元」。对象可填本人、伴侣、父亲或母亲。省略表示未指定，总金额可未知。建待办前须填数量。',
              ),
              TextField(
                controller: input,
                enabled: !busy && !saving,
                minLines: 3,
                maxLines: 6,
                decoration: const InputDecoration(hintText: '纸巾 本人 2 12.50'),
                onChanged: (_) => setState(() {
                  choosing = false;
                  rows = [];
                  labels = null;
                  message = '';
                  selected.clear();
                }),
              ),
              if (busy)
                TextButton(onPressed: cancel, child: const Text('取消整理，使用本机清单'))
              else if (!saving) ...[
                FilledButton(
                  onPressed: () => prepare(false),
                  child: const Text('使用本机清单'),
                ),
                TextButton(
                  onPressed: () => prepare(true),
                  child: const Text('预览模型整理内容'),
                ),
                ExpansionTile(
                  title: const Text('可外发品名'),
                  children: [const Text(goods)],
                ),
              ],
              Text(message),
              if (choosing) ...[
                for (final (i, r) in rows.indexed)
                  CheckboxListTile(
                    title: Text('第${i + 1}行 · ${r.name}'),
                    subtitle: r.allowed ? null : const Text('仅本机'),
                    value: outbound.contains(i),
                    onChanged: !r.allowed
                        ? null
                        : (v) => setState(() {
                            if (v == true) {
                              outbound.add(i);
                            } else {
                              outbound.remove(i);
                            }
                          }),
                  ),
                FilledButton(
                  onPressed: outbound.isEmpty ? null : preview,
                  child: const Text('核对外发正文'),
                ),
                TextButton(
                  onPressed: () => prepare(false),
                  child: const Text('取消归类'),
                ),
              ] else if (!busy && rows.isNotEmpty) ...[
                const Text('勾选表示已核对品名、对象、数量和总金额。修改原文后请重新核对。'),
                for (final (i, r) in rows.indexed)
                  CheckboxListTile(
                    title: Text(r.raw),
                    subtitle: Text(
                      '第${i + 1}行 · ${labels?[i] ?? "本机"}${r.count == null ? ' · 请补数量' : ''}',
                    ),
                    value: selected.contains(i),
                    onChanged: saving || r.count == null
                        ? null
                        : (v) => setState(() {
                            if (v == true) {
                              selected.add(i);
                            } else {
                              selected.remove(i);
                            }
                          }),
                  ),
                FilledButton(
                  onPressed: saving || selected.isEmpty ? null : save,
                  child: const Text('预览待办'),
                ),
              ],
            ],
          ),
  );
}

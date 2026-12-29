import 'card_alerts.dart';

import 'dart:convert';
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../api/client.g.dart';
import '../api/transport.dart';
import 'identity/data/identity_repository.dart';

int? openingAmount(String input, bool money) {
  final v = input.trim();
  if (!RegExp(money ? r'^[0-9]{1,8}(\.[0-9]{1,2})?$' : r'^[0-9]{1,10}$')
      .hasMatch(v)) {
    return null;
  }
  final pieces = v.split('.');
  final amount =
      int.parse(pieces.first) * (money ? 100 : 1) +
      (pieces.length == 2 ? int.parse(pieces.last.padRight(2, '0')) : 0);
  return amount <= 2147483647 ? amount : null;
}

String lessonUnitCost(int cents, int count) =>
    yuan((cents + count ~/ 2) ~/ count);

String yuan(int cents) =>
    '${cents ~/ 100}.${(cents % 100).toString().padLeft(2, "0")} 元';

class CardLink extends StatelessWidget {
  const CardLink(this.repo, this.owner, {super.key});
  final IdentityRepository repo;
  final String owner;
  @override
  Widget build(BuildContext context) => ListTile(
    leading: const Icon(Icons.wallet_outlined),
    title: const Text('我的卡包'),
    subtitle: const Text('私人旧卡 · 共同课次'),
    onTap: () => Navigator.push(
      context,
      MaterialPageRoute<void>(builder: (_) => _Shelf(repo, owner)),
    ),
  );
}

class _Shelf extends StatefulWidget {
  const _Shelf(this.repo, this.owner);
  final IdentityRepository repo;
  final String owner;
  @override
  State<_Shelf> createState() => _ShelfState();
}

class _ShelfState extends State<_Shelf> {
  final revision = IdentityRepository.sessionRevision.value;
  bool get current =>
      mounted && revision == IdentityRepository.sessionRevision.value;
  final name = TextEditingController(),
      shop = TextEditingController(),
      code = TextEditingController(),
      balance = TextEditingController();
  bool verified = false;
  String query = '', merchant = '', form = '实体', face = '', notice = '';
  bool money = true, busy = false;
  List<CardOpening> cards = [];
  final topUp = TextEditingController();
  List<AdjustmentReceipt> adjustments = [];
  CardAdjustment? retry;
  List<CardReceipt> history = [];
  List<ExpenseBook> books = [];
  String? selected;
  CardCharge? charge;
  CardRedemption? redemption;
  bool redeeming = false;
  final split = {
    for (final label in ['原价', '券抵', '储值抵', '另付'])
      label: TextEditingController(),
  };
  bool get waiting => charge != null || redemption != null;

  void deduct(CardOpening c, ExpenseBook? book, [ExpenseInput? entry]) {
    if (!current || busy || waiting) return;
    final values = split.values
        .map((v) => openingAmount(v.text, true))
        .toList();
    if (values.contains(null)) {
      setState(() => message = '请填写四项非负金额，最多两位小数');
      return;
    }
    final [price, coupon, amount, cash] = values.cast<int>();
    if (price != coupon + amount + cash || amount <= 0 || amount > c.amount) {
      setState(() => message = '三项合计须等于原价，储值抵扣须大于零且不能超过余额');
      return;
    }
    if ((book == null) != (cash == 0) ||
        (entry != null && entry.cents != cash)) {
      setState(() => message = '另付为零请选仅扣卡，有实付请选择金额一致的付款或确认新增实付');
      return;
    }
    redemption = CardRedemption(
      card: c.card,
      operation: const Uuid().v4(),
      relation: book?.relation ?? '00000000-0000-0000-0000-000000000000',
      payment: entry?.operation ?? const Uuid().v4(),
      before: c.amount,
      amount: amount,
      create: entry == null,
      original: price,
      coupon: coupon,
      cash: cash,
    );
    sync(sendCharge: true);
  }

  String message = '';

  Future<void> choose(CardOpening c, {bool redeem = false}) async {
    if (!current || busy || waiting) return;
    setState(() {
      busy = true;
      selected = c.card;
      redeeming = redeem;
      for (final f in split.values) {
        f.clear();
      }
      books = [];
      message = '正在核对账本';
      topUp.clear();
    });
    try {
      final data = await widget.repo.authenticatedOwner(
        widget.owner,
        (api, t) => api.expenseBooks(t),
      );
      if (!current) return;
      final lessons = await widget.repo.authenticatedOwner(
        widget.owner,
        (a, t) => a.lessonList(t),
      );
      if (!current) return;
      lessonPayments = lessons.courses.map((p) => p.ownPayment).toSet();
      books = data.books.where((b) => b.active).toList();
      message = books.isEmpty ? '暂无可用的共同账本' : '选本人全额付款，或录入尚未记账的新实付。不会发起支付。';
    } catch (_) {
      message = '请联网后重新核对账本';
    } finally {
      if (current) setState(() => busy = false);
    }
  }

  void submit(CardOpening c, ExpenseBook book, [ExpenseInput? entry]) {
    if (!current || busy || waiting) return;
    final amount = entry?.cents ?? openingAmount(topUp.text, true);
    if (amount == null || amount <= 0 || amount + c.amount > 2147483647) {
      setState(() => message = '请输入正金额，最多两位小数，余额上限 21474836.47 元');
      return;
    }
    charge = CardCharge(
      card: c.card,
      operation: const Uuid().v4(),
      relation: book.relation,
      payment: entry?.operation ?? const Uuid().v4(),
      before: c.amount,
      amount: amount,
      create: entry == null,
    );
    sync(sendCharge: true);
  }

  Set<String> lessonPayments = {};
  bool eligible(ExpenseBook b, ExpenseInput e) =>
      e.author == b.owner &&
      !lessonPayments.contains(e.operation) &&
      e.ownPaid == e.cents &&
      !history.any((r) => r.payment == e.operation) &&
      !b.refunds.any(
        (r) =>
            r.originalAuthor == b.owner && r.originalOperation == e.operation,
      ) &&
      !b.reviews.any(
        (r) => r.same && (r.author == b.owner ? r.mine : r.peer) == e.operation,
      );

  String lastUse(CardOpening c) {
    for (final r in history) {
      if (r.card == c.card && r.original > 0) {
        return '最近使用（按抵扣登记）：${DateTime.parse(r.recorded).toLocal().toString().substring(0, 16)}';
      }
    }
    return '最近使用：未知';
  }

  Iterable<Widget> controls(CardOpening c) sync* {
    for (final r in history.where((r) => r.card == c.card)) {
      if (r.original > 0) {
        yield Text(
          '原价 ${yuan(r.original)} · 券抵 ${yuan(r.coupon)} · 储值抵 ${yuan(r.amount)} · 另付 ${yuan(r.cash)}\n余 ${yuan(r.before - r.amount)}${r.cash == 0 ? "" : " · 付款尾号 ${r.payment.substring(30)}"}${r.refunded ? " · 已有退款，请核对商家余额" : ""}',
        );
        continue;
      }
      yield Text(
        '${r.create ? "新实付" : "关联付款"} +${yuan(r.amount)} · 余 ${yuan(r.before + r.amount)}\n付款尾号 ${r.payment.substring(30)}${r.refunded ? " · 已有退款，请核对商家余额" : ""}',
      );
    }
    if (waiting) {
      if ((charge?.card ?? redemption?.card) == c.card) {
        yield TextButton(
          onPressed: busy ? null : () => sync(sendCharge: true),
          child: Text(redemption == null ? '核对并重试本次充值' : '核对并重试本次抵扣'),
        );
      }
      return;
    }
    yield TextButton(
      onPressed: busy || pending != null ? null : () => choose(c),
      child: const Text('记录储值充值'),
    );
    yield TextButton(
      onPressed: busy || pending != null ? null : () => choose(c, redeem: true),
      child: const Text('组合抵扣'),
    );
    if (selected != c.card) return;
    if (redeeming) {
      yield const Text('只记另付金额，已有付款请直接关联。零实付无需账本。');
      for (final field in split.entries) {
        yield TextField(
          controller: field.value,
          readOnly: busy,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(labelText: '${field.key}（元）'),
        );
      }
      yield OutlinedButton(
        onPressed: busy ? null : () => deduct(c, null),
        child: const Text('仅扣卡 · 另付为零'),
      );
    }

    yield Text(message);
    if (books.isEmpty) return;
    yield const Text('已有付款 · 不再记账');
    for (final b in books) {
      for (final e in b.entries.where((e) => eligible(b, e))) {
        yield OutlinedButton(
          onPressed: busy
              ? null
              : () => redeeming ? deduct(c, b, e) : submit(c, b, e),
          child: Text(
            '关联 ${e.label} · ${yuan(e.cents)} · 尾号 ${e.operation.substring(30)}',
          ),
        );
      }
    }
    if (redeeming) {
      yield const Text('确认新增后共同账本仅显示「消费实付」和实付金额，不附卡片资料');
    } else {
      yield const Text('新实付会在共同账本记一笔「储值充值」，不附卡片资料');
      yield TextField(
        controller: topUp,
        readOnly: busy,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        decoration: const InputDecoration(labelText: '新实付金额（元）'),
      );
    }
    for (final b in books) {
      yield FilledButton(
        onPressed: busy ? null : () => redeeming ? deduct(c, b) : submit(c, b),
        child: Text('确认新增实付 · 与${b.peer}的账本'),
      );
    }
  }

  CardOpening? pending;
  @override
  void initState() {
    super.initState();
    IdentityRepository.sessionRevision.addListener(end);
    sync();
  }

  void end() {
    if (mounted) {
      setState(() {
        cards = [];
        lessonPayments.clear();
        history = [];
        adjustments = [];
        retry = null;
        books = [];
        selected = null;
        charge = null;
        redemption = null;
        for (final f in split.values) {
          f.clear();
        }
        topUp.clear();
        query = merchant = '';
        for (final field in [name, shop, balance, code]) {
          field.clear();
        }
        pending = null;
        face = '';
      });
    }
  }

  @override
  void dispose() {
    IdentityRepository.sessionRevision.removeListener(end);
    for (final c in [name, shop, code, balance]) {
      c.dispose();
    }
    topUp.dispose();
    for (final f in split.values) {
      f.dispose();
    }
    super.dispose();
  }

  Future<void> sync({
    bool sendCharge = false,
    bool adjust = false,
    bool save = false,
    String? clear,
  }) async {
    if (busy || !current) return;
    if (save && pending == null) {
      final value = openingAmount(balance.text, money);
      if (name.text.trim().isEmpty ||
          shop.text.trim().isEmpty ||
          value == null) {
        setState(() => notice = '填写卡名、商家和非负余量。金额最多两位小数，次数须为整数。');
        return;
      }
      pending = CardOpening(
        card: const Uuid().v4(),
        name: name.text.trim(),
        merchant: shop.text.trim(),
        barcode: code.text.trim(),
        face: face,
        amount: value,
        unit: money ? 'cent' : 'visit',
        form: form,
      );
    }
    setState(() {
      busy = true;
      verified = false;
      notice = '正在核对卡包';
    });
    try {
      if (adjust) {
        await widget.repo.authenticatedOwner(
          widget.owner,
          (a, t) => a.adjustCard(retry!, t),
        );
      }
      if (sendCharge) {
        await widget.repo.authenticatedOwner(
          widget.owner,
          (api, t) => redemption != null
              ? api.redeemCard(redemption!, t)
              : api.rechargeCard(charge!, t),
        );
      }
      if (save) {
        await widget.repo.authenticatedOwner(
          widget.owner,
          (api, t) => api.openCard(pending!, t),
        );
      }
      if (clear != null) {
        await widget.repo.authenticatedOwner(
          widget.owner,
          (api, t) => api.clearCardCode(CardReference(card: clear), t),
        );
      }
      if (!current) return;
      final result = await widget.repo.authenticatedOwner(
        widget.owner,
        (api, t) => api.myCards(t),
      );
      if (!current) return;
      verified = true;
      cards = result.items;
      history = result.history;
      adjustments = result.adjustments;
      if (adjustments.any(
        (a) => a.card == retry?.card && a.operation == retry?.operation,
      )) {
        retry = null;
      }
      selected = null;
      books = [];
      topUp.clear();
      if (waiting &&
          history.any(
            (r) => r.operation == (charge?.operation ?? redemption?.operation),
          )) {
        charge = null;
        redemption = null;
        for (final f in split.values) {
          f.clear();
        }
      }
      notice = '';
      if (pending != null && cards.any((c) => c.card == pending!.card)) {
        pending = null;
        for (final c in [name, shop, code, balance]) {
          c.clear();
        }
        face = '';
        notice = '已补录，收支不变';
      }
    } catch (e) {
      if (!current) return;
      if (adjust) {
        if (e is ApiFailure &&
            ['charge_conflict', 'invalid_input'].contains(e.code)) {
          retry = null;
          notice = '更正未保存，请刷新后核对余额和原因';
        } else {
          notice = '更正回执待核对，请联网重试';
        }
      } else if (sendCharge) {
        if (e is ApiFailure && e.code == 'charge_conflict') {
          charge = null;
          redemption = null;
          for (final f in split.values) {
            f.clear();
          }
          books = [];
          message = '余额或付款已变化，请刷新卡包并重新核对';
          notice = message;
        } else {
          notice = redemption != null ? '抵扣结果待核对，请联网重试' : '充值结果待核对，请联网重试';
        }
      } else if (e is ApiFailure && e.code == 'invalid_input') {
        pending = null;
        notice = '请检查文字或卡面格式';
      } else {
        notice = pending == null ? '暂时无法核对，请联网刷新' : '保存结果待核对，请联网后重试';
      }
    } finally {
      if (current) setState(() => busy = false);
    }
  }

  Future<void> pick() async {
    setState(() => busy = true);
    try {
      final file = await openFile(
        acceptedTypeGroups: [
          const XTypeGroup(
            label: '卡面',
            extensions: ['jpg', 'jpeg', 'png'],
            uniformTypeIdentifiers: ['public.jpeg', 'public.png'],
          ),
        ],
      );
      if (file == null || !current) return;
      if (await file.length() > 512000) throw const FormatException();
      final data = await file.readAsBytes();
      if (current) {
        face = base64Encode(data);
        notice = '已选卡面';
      }
    } catch (_) {
      if (current) notice = '请选择 500 KB 内的 PNG 或 JPEG';
    } finally {
      if (current) setState(() => busy = false);
    }
  }

  Widget field(String label, TextEditingController c, int limit) => TextField(
    controller: c,
    readOnly: busy || pending != null,
    maxLength: c == balance ? null : limit,
    enableSuggestions: false,
    autocorrect: false,
    decoration: InputDecoration(labelText: label, counterText: ''),
  );
  @override
  Widget build(BuildContext context) {
    if (!current) return const Scaffold(body: Center(child: Text('账号已切换，请返回')));
    final visible = cards.where(
      (c) =>
          c.name.toLowerCase().contains(query) &&
          (merchant.isEmpty || c.merchant == merchant),
    );
    final shops = cards.map((c) => c.merchant).toSet().toList()..sort();
    final locked = busy || pending != null;
    return Scaffold(
      appBar: AppBar(title: const Text('我的卡包')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (verified) CardAlerts(widget.repo, widget.owner, cards),
            ListTile(
              title: const Text('共同课次'),
              subtitle: const Text('登记购课 · 确认出席 · 回查流水'),
              onTap: locked
                  ? null
                  : () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => _Lessons(widget.repo, widget.owner),
                      ),
                    ),
            ),
            const Text('仅本人可见 · 按当前余额补录，不补记收支'),
            ExpansionTile(
              title: const Text('补录旧卡'),
              maintainState: true,
              children: [
                AbsorbPointer(
                  absorbing: locked,
                  child: Column(
                    children: [
                      field('卡名', name, 48),
                      field('商家或银行', shop, 48),
                      Wrap(
                        children: [
                          for (final f in ['实体', '虚拟', '礼品'])
                            ChoiceChip(
                              label: Text(f),
                              selected: f == form,
                              onSelected: (_) => setState(() => form = f),
                            ),
                        ],
                      ),
                      SegmentedButton<bool>(
                        segments: const [
                          ButtonSegment(value: true, label: Text('储值卡')),
                          ButtonSegment(value: false, label: Text('次卡')),
                        ],
                        selected: {money},
                        onSelectionChanged: (v) => setState(() {
                          money = v.first;
                          balance.clear();
                        }),
                      ),
                      field(money ? '剩余金额（元）' : '剩余次数', balance, 11),
                      field('手填条码（可选）', code, 128),
                      TextButton(
                        onPressed: face.isEmpty
                            ? pick
                            : () => setState(() => face = ''),
                        child: Text(face.isEmpty ? '选择卡面（可选）' : '移除卡面'),
                      ),
                      const Text('PNG / JPEG，最长边 2048 像素，最多 500 KB'),
                    ],
                  ),
                ),
                FilledButton(
                  onPressed: busy ? null : () => sync(save: true),
                  child: Text(pending == null ? '保存旧卡' : '重试同一张卡'),
                ),
              ],
            ),
            if (notice.isNotEmpty) Text(notice),
            TextButton(
              onPressed: busy ? null : () => sync(),
              child: const Text('刷新卡包'),
            ),
            TextField(
              decoration: const InputDecoration(
                labelText: '按卡名搜索',
                prefixIcon: Icon(Icons.search),
              ),
              onChanged: (v) => setState(() => query = v.trim().toLowerCase()),
            ),
            if (shops.isNotEmpty)
              Wrap(
                spacing: 6,
                children: [
                  for (final s in shops)
                    FilterChip(
                      label: Text(s),
                      selected: merchant == s,
                      onSelected: (v) => setState(() => merchant = v ? s : ''),
                    ),
                ],
              ),
            if (!busy && visible.isEmpty && notice.isEmpty)
              const Text('没有匹配的卡片'),
            for (final s in shops)
              if (visible.any((c) => c.merchant == s)) ...[
                Text(s, style: Theme.of(context).textTheme.titleMedium),
                for (final c in visible.where((c) => c.merchant == s))
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${c.name} · ${c.form}',
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  '储值金额\n${c.unit == "cent" ? yuan(c.amount) : "—"}',
                                ),
                              ),
                              Expanded(
                                child: Text(
                                  '剩余次数\n${c.unit == "visit" ? "${c.amount} 次" : "—"}',
                                ),
                              ),
                            ],
                          ),
                          Text(lastUse(c)),
                          for (final a in adjustments.reversed.where(
                            (a) => a.card == c.card,
                          ))
                            Text(
                              '本人更正 · ${DateTime.parse(a.recorded).toLocal()} · ${cardValue(c, a.before)} → ${cardValue(c, a.after)} · ${a.reason}',
                            ),
                          if (retry?.card == c.card)
                            TextButton(
                              onPressed: busy ? null : () => sync(adjust: true),
                              child: const Text('按原请求重试更正'),
                            )
                          else if (!locked && !waiting && retry == null)
                            _Correction(
                              key: ValueKey((c.card, c.amount)),
                              card: c,
                              save: (reason, after) {
                                retry = CardAdjustment(
                                  card: c.card,
                                  operation: const Uuid().v4(),
                                  reason: reason,
                                  before: c.amount,
                                  after: after!,
                                );
                                sync(adjust: true);
                              },
                            ),
                          if (c.unit == 'cent') ...controls(c),
                          if (c.face.isNotEmpty) _PrivateFace(c.face),
                          if (c.barcode.isNotEmpty) ...[
                            Text('手填条码 ${c.barcode}'),
                            const Text('卡面照片中可能仍有条码'),
                            TextButton(
                              onPressed: busy
                                  ? null
                                  : () => sync(clear: c.card),
                              child: const Text('清除手填条码'),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
              ],
          ],
        ),
      ),
    );
  }
}

// Decode privately without retaining card images in Flutter's global ImageCache.
class _PrivateFace extends StatefulWidget {
  _PrivateFace(this.value) : super(key: ValueKey(value));
  final String value;
  @override
  State<_PrivateFace> createState() => _PrivateFaceState();
}

class _PrivateFaceState extends State<_PrivateFace> {
  ui.Image? image;
  bool failed = false;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    try {
      final codec = await ui.instantiateImageCodec(
        base64Decode(widget.value),
        targetWidth: 640,
        allowUpscaling: false,
      );
      try {
        final frame = await codec.getNextFrame();
        if (!mounted) {
          frame.image.dispose();
          return;
        }
        setState(() => image = frame.image);
      } finally {
        codec.dispose();
      }
    } catch (_) {
      if (mounted) setState(() => failed = true);
    }
  }

  @override
  void dispose() {
    image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => failed
      ? const Text('卡面无法显示')
      : RawImage(image: image, height: 130, fit: BoxFit.contain);
}

// API returns newest slots first, including the original confirmation after reversal.
String? latestLesson(List<LessonEvent> events) =>
    events.where((e) => e.corrected.isEmpty).firstOrNull?.slot;

bool lessonDue(String? slot, bool enabled, DateTime now) {
  if (!enabled || slot == null) return false;
  final local = now.toUtc().add(const Duration(hours: 8));
  return DateTime.utc(local.year, local.month, local.day)
          .difference(DateTime.parse('${slot.substring(0, 10)}T00:00:00Z'))
          .inDays >=
      30;
}

class _Lessons extends StatefulWidget {
  const _Lessons(this.repo, this.owner);
  final IdentityRepository repo;
  final String owner;
  @override
  State<_Lessons> createState() => _LessonState();
}

class _LessonState extends State<_Lessons> {
  final revision = IdentityRepository.sessionRevision.value;
  bool get valid =>
      mounted && revision == IdentityRepository.sessionRevision.value;
  final count = TextEditingController(), paid = TextEditingController();
  final times = <String, TextEditingController>{};
  List<ExpenseBook> books = [];
  List<LessonView> packs = [];
  String message = '';
  bool busy = false;
  Future<void> Function(ApiClient, String)? pending;
  @override
  void initState() {
    super.initState();
    IdentityRepository.sessionRevision.addListener(expire);
    sync();
  }

  void expire() {
    if (mounted) {
      setState(() {
        packs = [];
        books = [];
        pending = null;
      });
    }
  }

  @override
  void dispose() {
    IdentityRepository.sessionRevision.removeListener(expire);
    for (final c in [paid, count, ...times.values]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> sync([Future<void> Function(ApiClient, String)? action]) async {
    if (!valid || busy) return;
    setState(() {
      busy = true;
      message = '正在核对';
      packs = [];
      books = [];
      pending = action;
    });
    try {
      if (action != null) {
        await widget.repo.authenticatedOwner(widget.owner, action);
        if (!valid) return;
        pending = null;
        count.clear();
        paid.clear();
        for (final c in times.values) {
          c.clear();
        }
      }
      final ledger = await widget.repo.authenticatedOwner(
        widget.owner,
        (a, t) => a.expenseBooks(t),
      );
      if (!valid) return;
      final data = await widget.repo.authenticatedOwner(
        widget.owner,
        (a, t) => a.lessonList(t),
      );
      if (!valid) return;
      books = ledger.books.where((b) => b.active).toList();
      packs = data.courses;
      message = books.isEmpty ? '暂无有效共同关系' : '';
    } catch (e) {
      if (!valid) return;
      if (e is ApiFailure &&
          [
            'lesson_empty',
            'lesson_conflict',
            'lesson_unavailable',
            'invalid_input',
          ].contains(e.code)) {
        pending = null;
        message = e.code == 'lesson_empty' ? '余次已用完' : '请核对权限和已出席的开课时间';
      } else {
        message = pending == null
            ? '暂时无法核对，请刷新'
            : '回执待核对，请按原请求重试。若退出，请先查流水和账本，勿重复登记';
      }
    } finally {
      if (valid) setState(() => busy = false);
    }
  }

  void buy(ExpenseBook b) {
    final n = openingAmount(count.text, false),
        amount = openingAmount(paid.text, true);
    if (n == null ||
        n < 1 ||
        n > 999 ||
        amount == null ||
        amount < 1 ||
        amount > 99999999) {
      setState(() => message = '请输入 1–999 次和有效实付金额（最多 999999.99 元）');
      return;
    }
    final body = LessonPurchase(
      operation: const Uuid().v4(),
      relation: b.relation,
      count: n,
      cents: amount,
    );
    sync((a, t) => a.buyLessons(body, t));
  }

  void use(LessonView p, String slot) {
    final body = Attendance(
      course: p.course,
      operation: const Uuid().v4(),
      slot: slot.trim(),
    );
    sync((a, t) => a.confirmLesson(body, t));
  }

  Widget input(String label, TextEditingController c) => TextField(
    controller: c,
    decoration: InputDecoration(labelText: label),
    readOnly: busy || pending != null,
  );
  Widget pack(LessonView p, ExpenseBook book) {
    final peer = book.peer;
    final receipt = book.entries
        .where((e) => e.author == book.owner && e.operation == p.ownPayment)
        .firstOrNull;
    final slot = times.putIfAbsent(p.course, () => TextEditingController());
    final latest = latestLesson(p.events);
    return Card(
      key: ValueKey(p.course),
      child: Column(
        children: [
          Text('与$peer · 课包 ${p.course.substring(0, 8)}'),
          Text('共 ${p.count} 次 · 余 ${p.remaining} 次'),
          if (receipt != null) ...[
            Text('购课时本人实付 ${yuan(receipt.cents)}'),
            Text('购课单次成本约 ${lessonUnitCost(receipt.cents, p.count)}（按总次数）'),
          ],
          if (latest == null) const Text('最近使用未知'),
          if (p.events.isNotEmpty)
            ExpansionTile(
              title: Text(latest == null ? '查看课次与更正记录' : '最近使用 $latest'),
              children: [
                for (final e in p.events) ...[
                  ListTile(
                    title: Text(e.slot),
                    subtitle: Text(
                      '${e.both
                          ? "双方已确认"
                          : e.mine
                          ? "本人已确认"
                          : "对方已确认"} · 首次登记 ${DateTime.parse(e.recorded).toLocal()}',
                    ),
                    trailing: e.mine || e.corrected.isNotEmpty
                        ? null
                        : TextButton(
                            onPressed: () => use(p, e.slot),
                            child: const Text('确认同场'),
                          ),
                  ),
                  if (e.corrected.isNotEmpty)
                    Text(
                      '已撤销 · ${e.byMe ? "本人" : "对方"} · ${DateTime.parse(e.corrected).toLocal()} · ${e.before} → ${e.before + 1} 次 · ${e.reason}',
                    )
                  else
                    _Correction(
                      key: ValueKey(e.slot),
                      save: (reason, _) {
                        final body = LessonUndo(
                          course: p.course,
                          slot: e.slot,
                          reason: reason,
                        );
                        sync((a, t) => a.undoLesson(body, t));
                      },
                    ),
                ],
              ],
            ),
          SwitchListTile(
            title: const Text('满 30 天未用时提醒我'),
            subtitle: const Text('仅本人打开或刷新本页时核对 · 按北京时间'),
            value: p.remind,
            onChanged: (v) => sync(
              (a, t) => a.lessonReminder(
                LessonReminder(course: p.course, enabled: v),
                t,
              ),
            ),
          ),
          if (p.remaining > 0 && lessonDue(latest, p.remind, DateTime.now()))
            const Text('距上次记录已满 30 天，请核对余次'),
          if (p.remaining > 0) ...[
            input('开课时间 YYYY-MM-DD HH:mm', slot),
            FilledButton(
              onPressed: () => use(p, slot.text),
              child: const Text('确认已出席，核销一次'),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!valid) return const Scaffold(body: Center(child: Text('账号已切换，请返回')));
    return Scaffold(
      appBar: AppBar(title: const Text('共同课次')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            const Text('同一课包按北京时间的开课日期和分钟认定同场。请先展开最近使用核对，双方确认只扣一次。'),
            Text(message),
            TextButton(
              onPressed: busy ? null : () => sync(pending),
              child: Text(pending == null ? '刷新课次' : '按原请求重试'),
            ),
            for (final b in books)
              for (final p in packs.where((p) => p.relation == b.relation))
                pack(p, b),
            if (books.isNotEmpty) ...[
              const Divider(),
              const Text('仅登记尚未入账的本人新实付，不发起支付。所选伴侣可查看课次并核销，不共享私人旧卡。'),
              input('购课次数', count),
              input('实付元', paid),
              for (final b in books)
                OutlinedButton(
                  onPressed: () => buy(b),
                  child: Text('与${b.peer}共享课次并记一笔实付'),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

String cardValue(CardOpening c, int amount) =>
    c.unit == 'cent' ? yuan(amount) : '$amount 次';

class _Correction extends StatefulWidget {
  const _Correction({super.key, this.card, required this.save});
  final CardOpening? card;
  final void Function(String, int?) save;
  @override
  State<_Correction> createState() => _CorrectionState();
}

class _CorrectionState extends State<_Correction> {
  String reason = '', value = '';
  @override
  Widget build(BuildContext context) {
    final c = widget.card;
    final money = c?.unit == 'cent';
    final after = openingAmount(value, money);
    return ExpansionTile(
      title: Text(c == null ? '撤销误扣' : '更正余额或余次'),
      children: [
        if (c != null)
          TextField(
            decoration: InputDecoration(
              labelText: money ? '更正后金额（元）' : '更正后次数',
            ),
            onChanged: (v) => setState(() => value = v),
          ),
        TextField(
          decoration: const InputDecoration(labelText: '更正原因'),
          maxLength: 80,
          onChanged: (v) => setState(() => reason = v.trim()),
        ),
        Text(
          c == null
              ? '恢复 1 次，与对方共享原因。保留出席记录，不生成退款。'
              : '仅本人可见，原凭据与收支不变。${after == null ? "" : "${cardValue(c, c.amount)} → ${cardValue(c, after)}"}',
        ),
        FilledButton(
          onPressed:
              reason.isEmpty ||
                  c != null && (after == null || after == c.amount)
              ? null
              : () => widget.save(reason, after),
          child: Text(c == null ? '确认恢复一次' : '确认更正'),
        ),
      ],
    );
  }
}

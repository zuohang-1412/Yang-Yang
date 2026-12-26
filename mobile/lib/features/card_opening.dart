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
    subtitle: const Text('补录家中旧卡 · 仅本人可见'),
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
  String query = '', merchant = '', form = '实体', face = '', notice = '';
  bool money = true, busy = false;
  List<CardOpening> cards = [];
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
    super.dispose();
  }

  Future<void> sync({bool save = false, String? clear}) async {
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
      notice = '正在核对卡包';
    });
    try {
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
      cards = result.items;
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
      if (e is ApiFailure && e.code == 'invalid_input') {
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
                          const Text('最近使用：未知'),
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

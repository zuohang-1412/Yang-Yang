import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import 'expenses.dart';
import 'identity/data/identity_repository.dart';

typedef ReceiptDraft = ({String merchant, String amount});

ReceiptDraft receiptFields(String text) {
  final label = RegExp(
    r'^(?:实付(?:金额)?|实际支付|amount paid|paid)\s*[:：]?\s*',
    caseSensitive: false,
  );
  final price = RegExp(r'^[¥￥]?\s*(\d{1,8}(?:\.\d{1,2})?)\s*元?$');
  final shop = RegExp(
    r'^(?:商[户戶](?:名称)?|店名|merchant\b)\s*[:：]?\s*',
    caseSensitive: false,
  );
  final metadata = RegExp(
    r'^(?:号|號|编号|編號|编码|代码|账户|账号|电话|電話|联系|地址|网址|税号|终端|订单|ID\b|NO\b|NUMBER\b|PHONE\b|ADDRESS\b)',
    caseSensitive: false,
  );
  final amounts = <String>[], shops = <String>[];
  for (final raw in text.split('\n')) {
    final line = raw
        .trim()
        .replaceAll(RegExp(r'(?<=[一-龥])\s+(?=[一-龥])'), '')
        .replaceAll('．', '.');
    if (label.hasMatch(line)) {
      final match = price.firstMatch(line.replaceFirst(label, ''));
      amounts.add(match?.group(1) ?? '');
    }
    if (shop.hasMatch(line)) {
      final name = line.replaceFirst(shop, '').trim();
      if (validExpenseLabel(name) &&
          !metadata.hasMatch(name) &&
          !name.contains(RegExp(r'[:：]')) &&
          RegExp(r'[一-龥a-zA-Z]').hasMatch(name)) {
        shops.add(name);
      }
    }
  }
  final cents = amounts.length == 1 ? expenseCents(amounts.single) : null;
  return (
    merchant: shops.length == 1 ? shops.single : '',
    amount: cents != null && cents > 0 ? money(cents) : '',
  );
}

class ReceiptEntry extends StatelessWidget {
  @visibleForTesting
  static Future<Uint8List?> Function()? testPhoto;
  const ReceiptEntry(this.owner, this.repo, {super.key});
  final String owner;
  final IdentityRepository repo;
  Widget forDraft({required bool replaceAmount}) =>
      _Receipt(this, replaceAmount: replaceAmount);

  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
    icon: const Icon(Icons.receipt_long_outlined),
    label: const Text('记一笔 · 本机票据'),
    onPressed: () =>
        Navigator.of(context)
            .push(MaterialPageRoute<void>(builder: (_) => _Receipt(this))),
  );
}

class _Receipt extends StatefulWidget {
  const _Receipt(this.entry, {this.replaceAmount});
  final bool? replaceAmount;
  final ReceiptEntry entry;
  @override
  State<_Receipt> createState() => _ReceiptState();
}

class _ReceiptState extends State<_Receipt> {
  final revision = IdentityRepository.sessionRevision.value,
      scope = IdentityRepository.receiptScope.value;
  final merchant = TextEditingController(), amount = TextEditingController();
  final signals = Listenable.merge([
    IdentityRepository.sessionRevision,
    IdentityRepository.receiptScope,
  ]);
  static const channel = MethodChannel('yangyang/reminders');
  int generation = 0;
  bool reading = false, busy = false, review = false;
  String id = const Uuid().v4(), status = '';
  List<Map<String, dynamic>> rows = [];
  bool get current =>
      mounted &&
      revision == IdentityRepository.sessionRevision.value &&
      scope == IdentityRepository.receiptScope.value;
  @override
  void initState() {
    super.initState();
    signals.addListener(invalidate);
    ledger(false);
  }

  void invalidate() {
    if (mounted) {
      setState(() {
        clear();
        rows = [];
      });
    }
  }

  void clear() {
    generation++;
    reading = review = false;
    merchant.clear();
    amount.clear();
    id = const Uuid().v4();
    status = '';
  }

  @override
  void dispose() {
    signals.removeListener(invalidate);
    merchant.dispose();
    amount.dispose();
    super.dispose();
  }

  Future<void> ledger(bool save, {String? remove}) async {
    if (busy || !current || reading || save && !review) return;
    final entry = widget.entry;
    busy = true;
    if (save || remove != null) {
      setState(() {
        review = false;
      });
    }
    try {
      final result = await entry.repo.receipts(
        entry.owner,
        revision,
        scope,
        remove: remove,
        operation: save ? id : null,
        merchant: merchant.text,
        cents: expenseCents(amount.text),
      );
      if (!current) return;
      setState(() {
        rows = result;
        if (remove != null) status = '已删除本机记录';
        if (save) {
          clear();
          status = '已记入本人本机账本';
        }
      });
    } catch (_) {
      if (current) setState(() => status = '暂时无法核对账本，请返回重开查看记录');
    } finally {
      if (current) setState(() => busy = false);
    }
  }

  Future<void> scan() async {
    if (!current || busy || reading) return;
    final token = ++generation;
    bool valid() => current && generation == token;
    setState(() {
      reading = true;
      review = false;
      status = '正在本机识别';
    });
    try {
      final bytes =
          await (ReceiptEntry.testPhoto?.call() ??
              channel.invokeMethod<Uint8List>('journalPhoto'));
      if (!valid()) return;
      if (bytes == null) {
        setState(() => status = '已取消选图，可手填');
        return;
      }
      final text = await channel
          .invokeMethod<String>('receiptOCR', bytes)
          .timeout(const Duration(seconds: 30));
      if (!valid()) return;
      final draft = receiptFields(text ?? '');
      setState(() {
        merchant.text = draft.merchant;
        amount.text = draft.amount;
        status = draft.merchant.isEmpty || draft.amount.isEmpty
            ? '无法确定的字段已留空，请手填'
            : '请对照原票核实商户和实付';
      });
    } catch (_) {
      if (valid()) setState(() => status = '识别失败，可手填或另选 4 MB 以内的图片');
    } finally {
      if (valid()) setState(() => reading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final forDraft = widget.replaceAmount != null;
    final cents = expenseCents(amount.text);
    final valid =
        validExpenseLabel(merchant.text) && cents != null && cents > 0;
    return Scaffold(
      appBar: AppBar(title: Text(forDraft ? '票据识别' : '本人本机账本')),
      body: !current
          ? const Text('范围已变化，请返回重开')
          : ListView(
              padding: const EdgeInsets.all(20),
              children: [
                if (forDraft)
                  const Text('照片仅在本机识别。填入草稿后，点保存才会同步到账户。')
                else
                  const Text(
                    '照片只在本机识别，不保存图片、原文和商品明细。确认后仅在本机记录商户、实付和时间，不进共同账本。',
                  ),
                OutlinedButton(
                  onPressed: busy || reading ? null : scan,
                  child: const Text('选票据照片识别'),
                ),
                Text(status),
                for (final field in [merchant, amount])
                  TextField(
                    controller: field,
                    enabled: !busy && !reading,
                    maxLength: field == merchant ? 48 : 11,
                    enableSuggestions: false,
                    autocorrect: false,
                    keyboardType: field == merchant
                        ? TextInputType.text
                        : const TextInputType.numberWithOptions(decimal: true),
                    decoration: InputDecoration(
                      labelText: field == merchant ? '商户' : '实付金额（元）',
                    ),
                    onChanged: (_) => setState(() {
                      review = false;
                      status = '';
                    }),
                  ),
                if (!valid) const Text('请输入商户和大于零的金额，最多两位小数'),
                CheckboxListTile(
                  value: review,
                  onChanged: valid && !busy && !reading
                      ? (v) => setState(() => review = v == true)
                      : null,
                  title: const Text('已核对商户和实付金额'),
                ),
                if (forDraft) ...[
                  FilledButton(
                    onPressed: review && !busy && !reading && current
                        ? () => Navigator.pop<ReceiptDraft>(context, (
                            amount: amount.text.trim(),
                            merchant: merchant.text.trim(),
                          ))
                        : null,
                    child: Text(widget.replaceAmount! ? '替换草稿金额' : '填入账目草稿'),
                  ),
                  TextButton(
                    onPressed: review && !busy ? () => ledger(true) : null,
                    child: const Text('仅存入本机账本'),
                  ),
                ] else
                  FilledButton(
                    onPressed: review && !busy ? () => ledger(true) : null,
                    child: const Text('确认入账'),
                  ),
                TextButton(
                  onPressed: busy ? null : () => setState(clear),
                  child: const Text('取消草稿'),
                ),
                const Divider(),
                const Text('本人本机记录'),
                for (final row in rows)
                  ListTile(
                    trailing: IconButton(
                      icon: const Icon(Icons.delete_outline),
                      tooltip: '删除本机记录',
                      onPressed: busy || reading
                          ? null
                          : () async {
                              final yes = await showDialog<bool>(
                                context: context,
                                builder: (ctx) => AlertDialog(
                                  title: const Text('永久删除这笔本机记录？'),
                                  actions: [
                                    TextButton(
                                      onPressed: () => Navigator.pop(ctx),
                                      child: const Text('保留'),
                                    ),
                                    TextButton(
                                      onPressed: () => Navigator.pop(ctx, true),
                                      child: const Text('确认删除'),
                                    ),
                                  ],
                                ),
                              );
                              if (yes == true && current) {
                                await ledger(
                                  false,
                                  remove: row['id'] as String,
                                );
                              }
                            },
                    ),
                    title: Text(
                      '${row['merchant']} · ${money(row['cents'] as int)} 元',
                    ),
                    subtitle: Text(
                      (row['date'] as String)
                          .substring(0, 16)
                          .replaceFirst('T', ' '),
                    ),
                  ),
              ],
            ),
    );
  }
}

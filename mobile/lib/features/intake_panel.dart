import 'dart:ui' as ui;
import 'dart:isolate';

import 'package:zxing_lib/zxing.dart' as zx;
import 'package:zxing_lib/common.dart' as zx;
import 'package:zxing_lib/multi.dart' as zx;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:uuid/uuid.dart';

import 'diary_store.dart';
import 'intake.dart';

class IntakePanel extends StatefulWidget {
  const IntakePanel(this.owner, this.verify, this.refresh, {super.key});
  @visibleForTesting
  static Future<Uint8List?> Function(bool barcode)? testPhoto;
  final String owner;
  final Future<bool> Function() verify;
  final VoidCallback refresh;
  @override
  State<IntakePanel> createState() => _Panel();
}

class _Panel extends State<IntakePanel> {
  static const media = MethodChannel('yangyang/reminders'),
      voice = MethodChannel('yangyang/voice');
  final rows = <StockEntry>[];
  final fields = List.generate(6, (_) => TextEditingController());
  String code = '', hint = '', source = '';
  bool busy = false,
      duplicate = false,
      approved = false,
      editing = false,
      listening = false;
  int? index;
  @override
  void dispose() {
    if (listening) stopVoice();
    for (final f in fields) {
      f.dispose();
    }
    super.dispose();
  }

  Future<void> stopVoice() async {
    try {
      await voice.invokeMethod<void>('cancel');
    } on Exception {
      return;
    }
  }

  void clear() {
    for (final f in fields) {
      f.clear();
    }
    code = source = hint = '';
    editing = duplicate = approved = false;
    index = null;
  }

  void edit(StockEntry row, int? i) {
    final values = [
      row.name,
      row.spec,
      row.location,
      row.count.toString(),
      row.each.toString(),
      row.unit,
    ];
    for (final (j, v) in values.indexed) {
      fields[j].text = v;
    }
    code = row.code;
    approved = row.approved;
    duplicate = approved;
    editing = true;
    index = i;
  }

  Future<String?> scan() async {
    var done = false;
    return Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (ctx) => Scaffold(
          appBar: AppBar(title: const Text('扫描商品条码')),
          body: MobileScanner(
            errorBuilder: (_, _) =>
                const Center(child: Text('相机不可用，请检查权限或返回选图。')),
            onDetect: (capture) {
              final raw = capture.barcodes.singleOrNull?.rawValue;
              if (done ||
                  raw == null ||
                  ModalRoute.of(ctx)?.isCurrent != true) {
                return;
              }
              done = true;
              Navigator.pop(ctx, raw);
            },
          ),
        ),
      ),
    );
  }

  Future<String?> fromPhoto(bool barcode) async {
    final data =
        await (IntakePanel.testPhoto?.call(barcode) ??
            media.invokeMethod<Uint8List>('journalPhoto'));
    if (data == null || !mounted) return null;
    if (!barcode) {
      return await media.invokeMethod<String>('receiptOCR', data) ?? '';
    }
    return decodeStockPhoto(data);
  }

  Future<void> start(String mode) async {
    if (busy || editing) return;
    setState(() {
      busy = true;
      clear();
    });
    try {
      final barcode = mode == '扫码' || mode == '图片条码';
      String? value;
      if (mode == '语音') {
        listening = true;
        try {
          value =
              await voice
                  .invokeMethod<String>('listen')
                  .timeout(const Duration(seconds: 30)) ??
              '';
        } finally {
          if (mounted) await stopVoice();
          listening = false;
        }
      } else if (mode == '扫码') {
        value = await scan();
      } else if (mode != '手填') {
        value = await fromPhoto(barcode);
      } else {
        value = '手填';
      }
      if (!mounted || value == null) return;
      value = value.trim();
      if (value.isEmpty || value.length > (barcode ? 128 : 2000)) {
        throw const FormatException();
      }
      final prior = barcode
          ? rows.reversed
                    .where((r) => codeKey(r.code) == codeKey(value!))
                    .firstOrNull ??
                await lookupStock(widget.owner, widget.verify, value)
          : null;
      if (!mounted || !await widget.verify() || !mounted) return;
      final pack = barcode ? null : parsePack(value);
      final text = barcode || mode == '手填' ? '' : value;
      edit(
        StockEntry(
          '',
          prior?.name ?? pack?.$1 ?? text.split('\n').first,
          prior?.spec ?? '',
          prior?.location ?? '',
          pack?.$2 ?? 1,
          prior?.each ?? pack?.$3 ?? 1,
          prior?.unit ?? pack?.$4 ?? '',
          barcode ? value : '',
        ),
        null,
      );
      source = text;
      duplicate = prior != null;
      if (text.isNotEmpty && pack == null) {
        fields[3].clear();
        fields[4].clear();
      }
    } catch (_) {
      hint = '未获权限、设备不支持或未能识别单件物品，请重试或手填。';
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  StockEntry get entry {
    final f = fields.map((e) => e.text.trim()).toList();
    return StockEntry(
      index == null ? const Uuid().v4() : rows[index!].id,
      f[0],
      f[1],
      f[2],
      int.tryParse(f[3], radix: 10) ?? 0,
      int.tryParse(f[4], radix: 10) ?? 0,
      f[5],
      code,
      approved: approved,
    );
  }

  Future<void> save() async {
    if (busy || editing || rows.isEmpty) return;
    setState(() {
      busy = true;
      hint = '';
    });
    try {
      await storeBasket(widget.owner, widget.verify, rows);
      if (!mounted) return;
      rows.clear();
      hint = '已入库';
      widget.refresh();
    } catch (_) {
      hint = '未确认入库，请核对重复条码和账号后重试。';
      if (mounted) {
        for (final (i, r) in rows.indexed) {
          if (!mounted) return;
          if (r.code.isNotEmpty &&
              !r.approved &&
              await knownBarcode(
                widget.owner,
                widget.verify,
                r.code,
              ).catchError((_) => false)) {
            if (!mounted ||
                !await widget.verify().catchError((_) => false) ||
                !mounted) {
              return;
            }
            edit(r, i);
            duplicate = true;
            break;
          }
        }
      }
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => ExpansionTile(
    title: const Text('扫码与批量建档'),
    subtitle: Text('暂存 ${rows.length} 件 · 确认前不入库，离页不保留'),
    children: [
      if (busy) const LinearProgressIndicator(),
      if (hint.isNotEmpty) Text(hint),
      if (!editing && !busy)
        Wrap(
          children: [
            for (final mode in ['扫码', '图片条码', '包装照片', '语音', '手填'])
              TextButton(onPressed: () => start(mode), child: Text(mode)),
          ],
        ),
      if (editing) ...[
        if (code.isNotEmpty) Text('条码 $code'),
        if (source.isNotEmpty) Text('本机识别，请核对\n$source'),
        if (duplicate)
          CheckboxListTile(
            value: approved,
            onChanged: (v) => setState(() => approved = v ?? false),
            title: const Text('暂存篮或库存已有此码，仍要另建一件'),
          ),
        for (final (i, label) in [
          '物品名称',
          '规格',
          '存放位置',
          '组数',
          '每组数量',
          '计量单位',
        ].indexed)
          TextField(
            controller: fields[i],
            decoration: InputDecoration(labelText: label),
            onChanged: (_) => setState(() {}),
          ),
        Text(
          entry.valid
              ? '${entry.count} × ${entry.each} = ${entry.total} ${entry.unit}'
              : '请填齐各项，数量为正整数，合计最多 99999999',
        ),
        Wrap(
          children: [
            TextButton(
              onPressed: () => setState(clear),
              child: const Text('取消本件'),
            ),
            FilledButton(
              onPressed: !entry.valid || duplicate && !approved
                  ? null
                  : () => setState(() {
                      final r = entry;
                      if (index == null) {
                        rows.add(r);
                      } else {
                        rows[index!] = r;
                      }
                      clear();
                    }),
              child: const Text('放入暂存篮'),
            ),
          ],
        ),
      ],
      for (final (i, r) in rows.indexed)
        ListTile(
          title: Text(r.label),
          subtitle: Text(
            '${r.location} · ${r.count} × ${r.each} = ${r.total} ${r.unit}\n${r.code}',
          ),
          onTap: busy || editing ? null : () => setState(() => edit(r, i)),
          trailing: IconButton(
            tooltip: '移除',
            onPressed: busy || editing
                ? null
                : () => setState(() => rows.removeAt(i)),
            icon: const Icon(Icons.close),
          ),
        ),
      if (rows.isNotEmpty && !editing && !busy)
        Wrap(
          children: [
            TextButton(
              onPressed: () => setState(() {
                rows.clear();
                clear();
              }),
              child: const Text('取消整篮'),
            ),
            FilledButton(onPressed: save, child: Text('确认入库 ${rows.length} 件')),
          ],
        ),
    ],
  );
}

Future<String> decodeStockPhoto(Uint8List data) async {
  if (data.length > 4194304) throw const FormatException();
  final codec = await ui.instantiateImageCodecWithSize(
    await ui.ImmutableBuffer.fromUint8List(data),
    getTargetSize: (w, h) {
      if (w <= 1600 && h <= 1600) return const ui.TargetImageSize();
      return w >= h
          ? const ui.TargetImageSize(width: 1600)
          : const ui.TargetImageSize(height: 1600);
    },
  );
  try {
    final image = (await codec.getNextFrame()).image;
    try {
      final pixels = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (pixels == null) return '';
      final w = image.width, h = image.height;
      return await Isolate.run(() => readStockPixels(w, h, pixels));
    } finally {
      image.dispose();
    }
  } finally {
    codec.dispose();
  }
}

String readStockPixels(int w, int h, ByteData pixels) {
  final source = zx.RGBLuminanceSource(
    w,
    h,
    pixels.buffer.asUint32List(pixels.offsetInBytes, w * h),
  );
  final bitmap = zx.BinaryBitmap(zx.HybridBinarizer(source));
  return zx.GenericMultipleBarcodeReader(zx.MultiFormatReader())
          .decodeMultiple(bitmap, const zx.DecodeHint(tryHarder: true))
          .singleOrNull
          ?.text ??
      '';
}

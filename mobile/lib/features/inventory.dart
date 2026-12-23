import 'package:uuid/uuid.dart';

import 'diary_store.dart';

import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'identity/data/identity_repository.dart';
import 'offline_record.dart';

bool matchesItem(Map<String, dynamic> item, String query) {
  final key = query.trim().toLowerCase();
  return [
    'name',
    'location',
  ].any((k) => (item[k] as String).toLowerCase().contains(key));
}

int? itemQuantity(String text) =>
    RegExp(r'^[1-9][0-9]{0,7}$').hasMatch(text.trim())
    ? int.parse(text.trim())
    : null;

class Inventory extends StatefulWidget {
  const Inventory({super.key, required this.owner, required this.repo});
  final String owner;
  final IdentityRepository repo;
  @override
  State<Inventory> createState() => _InventoryState();
}

class _InventoryState extends State<Inventory> {
  final fields = List.generate(5, (_) => TextEditingController());
  final revision = IdentityRepository.sessionRevision.value;
  bool busy = false, hidden = true, ready = false;
  String? error;
  Uint8List? draft;
  String operation = const Uuid().v4();
  List<Map<String, dynamic>> items = [];
  bool get current =>
      mounted && revision == IdentityRepository.sessionRevision.value;
  @override
  void initState() {
    super.initState();
    IdentityRepository.sessionRevision.addListener(invalidate);
  }

  void invalidate() {
    if (mounted) {
      setState(() {
        items = [];
        draft = null;
        hidden = true;
      });
    }
  }

  @override
  void dispose() {
    IdentityRepository.sessionRevision.removeListener(invalidate);
    for (final f in fields) {
      f.dispose();
    }
    super.dispose();
  }

  Future<void> refresh({bool? mask, Map<String, dynamic>? add}) async {
    if (busy || !current) return;
    setState(() {
      busy = true;
      error = null;
      if (mask == true) hidden = true;
    });
    try {
      final data = await localInventory(
        widget.owner,
        () async =>
            current &&
            await widget.repo.diaryOwner() == widget.owner &&
            current,
        mask: mask,
        add: add,
      );
      if (!current) return;
      if (add != null) {
        operation = const Uuid().v4();
        for (final f in fields) {
          f.clear();
        }
        draft = null;
      }
      setState(() {
        items = data.items;
        hidden = data.hidden;
        ready = true;
      });
    } catch (_) {
      if (current) {
        setState(() {
          hidden = true;
          ready = false;
          error = '未能核对本机物品，请重试';
        });
      }
    } finally {
      if (current) setState(() => busy = false);
    }
  }

  Future<void> pick() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final bytes = await const MethodChannel('yangyang/reminders')
          .invokeMethod<Uint8List>('journalPhoto');
      if (!current || bytes == null) return;
      final image = await decodePhoto(bytes, preview: true);
      try {
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        if (current && png != null) {
          draft = png.buffer.asUint8List();
        }
      } finally {
        image.dispose();
      }
    } catch (_) {
      if (current) error = '请选择不超过 4 MB 的有效照片';
    } finally {
      if (current) setState(() => busy = false);
    }
  }

  void save() {
    final values = fields.map((f) => f.text.trim()).toList();
    final count = itemQuantity(values[2]);
    if (count == null || [0, 1, 3].any((i) => values[i].isEmpty)) {
      setState(() => error = '请填写名称、位置、单位和最多八位的正整数数量');
      return;
    }
    refresh(
      add: {
        'id': operation,
        'name': values[0],
        'location': values[1],
        'quantity': count,
        'unit': values[3],
        'photo': draft,
      },
    );
  }

  Widget thumbnail(Uint8List photo) => Image.memory(
    photo,
    errorBuilder: (_, _, _) => const Icon(Icons.broken_image),
    width: 56,
    height: 56,
    fit: BoxFit.cover,
    semanticLabel: '私人物品缩略图',
  );
  @override
  Widget build(BuildContext context) {
    if (!current) return const SizedBox.shrink();
    final results = items
        .where((r) => matchesItem(r, fields.last.text))
        .toList();
    return ExpansionTile(
      title: const Text('按位置找物品'),
      subtitle: const Text('本机保存 · 仅自己可见'),
      onExpansionChanged: (open) {
        if (open && !ready) refresh();
      },
      children: [
        if (busy) const LinearProgressIndicator(),
        if (error != null) Text(error!),
        if (!ready && !busy)
          TextButton(onPressed: refresh, child: const Text('重新读取物品')),
        if (ready) ...[
          SwitchListTile(
            title: const Text('遮挡私人物品缩略图'),
            value: hidden,
            onChanged: busy ? null : (v) => refresh(mask: v),
          ),
          for (int i = 0; i < 4; i++)
            TextField(
              key: ValueKey('item$i'),
              controller: fields[i],
              enabled: !busy,
              maxLength: [48, 96, 8, 12][i],
              keyboardType: i == 2 ? TextInputType.number : TextInputType.text,
              decoration: InputDecoration(
                labelText: ['物品名称', '存放位置', '数量', '单位（如包）'][i],
              ),
            ),
          if (draft != null && !hidden) thumbnail(draft!),
          TextButton(
            onPressed: busy ? null : pick,
            child: Text(draft == null ? '添加物品照片' : '更换物品照片'),
          ),
          FilledButton(
            onPressed: busy ? null : save,
            child: const Text('登记物品'),
          ),
          TextField(
            key: const ValueKey('item4'),
            controller: fields.last,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(labelText: '搜索名称或位置'),
          ),
          if (results.isEmpty) Text(items.isEmpty ? '还没有物品' : '没有匹配的物品'),
          for (final row in results)
            ExpansionTile(
              key: ValueKey(row['id']),
              title: Text(row['name']),
              subtitle: Text(row['location']),
              leading: hidden || row['photo'] == null
                  ? null
                  : thumbnail(row['photo']),
              children: [
                Text("${row['quantity']} ${row['unit']}"),
                if (!hidden && row['photo'] != null) thumbnail(row['photo']),
              ],
            ),
        ],
      ],
    );
  }
}

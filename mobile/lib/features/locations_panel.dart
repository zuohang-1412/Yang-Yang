part of 'inventory.dart';

class _Marker extends StatelessWidget {
  const _Marker(this.row, this.pin, this.open);
  final Map<String, dynamic> row, pin;
  final VoidCallback open;
  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: open,
    child: Column(
      children: [
        _pin(pin['photo'], pin['x'], pin['y']),
        Text("从照片找回 · ${row['name']} · ${pin['place']}"),
      ],
    ),
  );
}

Widget _pin(Uint8List bytes, double x, double y) => SizedBox(
  width: 220,
  child: Stack(
    children: [
      Image.memory(bytes, width: 220, excludeFromSemantics: true),
      Positioned.fill(
        child: FractionalTranslation(
          translation: Offset(x - .5, y - .5),
          child: const Center(
            child: Icon(
              Icons.my_location,
              color: Colors.red,
              shadows: [Shadow(color: Colors.white, blurRadius: 5)],
            ),
          ),
        ),
      ),
    ],
  ),
);
typedef _SavePlace = Future<void> Function(
  String,
  String,
  int,
  String,
  Uint8List?,
  double,
  double,
  String,
);

class _LocationPanel extends StatefulWidget {
  const _LocationPanel({super.key, required this.row, required this.save});
  final Map<String, dynamic> row;
  final _SavePlace? save;
  @override
  State<_LocationPanel> createState() => _LocationState();
}

class _LocationState extends State<_LocationPanel> {
  final path = TextEditingController(),
      number = TextEditingController(),
      box = TextEditingController(),
      fields = TextEditingController();
  String? source, error;
  String request = const Uuid().v4();
  Uint8List? photo;
  double x = .5, y = .5;
  bool picking = false, locked = false;
  @override
  void dispose() {
    for (final c in [path, number, box, fields]) {
      c.dispose();
    }
    super.dispose();
  }

  void edit(String from, String to) {
    setState(() {
      source = from;
      locked = to.isNotEmpty;
      path.text = to;
      number.text = (widget.row['places'][to] ?? '').toString();
      final parts = (widget.row['labels'][to] ?? '').toString().split('\n');
      box.text = parts.first;
      fields.text = parts.skip(1).join('\n');
      photo = null;
      error = null;
      request = const Uuid().v4();
    });
  }

  Future<void> choose() async {
    setState(() => picking = true);
    try {
      final bytes = await const MethodChannel('yangyang/reminders')
          .invokeMethod<Uint8List>('journalPhoto');
      if (!mounted || bytes == null) return;
      final image = await decodePhoto(bytes, preview: true);
      try {
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        if (mounted) {
          setState(() {
            photo = data?.buffer.asUint8List();
            x = y = .5;
          });
        }
      } finally {
        image.dispose();
      }
    } catch (_) {
      if (mounted) setState(() => error = '请选择有效照片');
    } finally {
      if (mounted) setState(() => picking = false);
    }
  }

  Future<void> submit() async {
    final to = locked
        ? path.text
        : path.text.split('/').map((v) => v.trim()).join('/');
    final n = source == '' && number.text.trim() == '0'
        ? 0
        : itemQuantity(number.text);
    if (n == null || to.split('/').contains('') || to == source) {
      setState(() => error = '请核对位置层级和整数数量');
      return;
    }
    if (!locked && widget.row['places'].containsKey(to)) {
      if (source == '') {
        setState(() => error = '该位置已有库存，请选择对应的盘点按钮');
        return;
      }
      if (box.text.trim().isNotEmpty || fields.text.trim().isNotEmpty) {
        setState(() => error = '移入已有位置会保留原标签，请清空标签后移动，再单独盘点修改');
        return;
      }
    }
    try {
      await widget.save!(
        source!,
        to,
        n,
        '${box.text.trim()}\n${fields.text.trim()}',
        photo,
        x,
        y,
        request,
      );
    } catch (_) {
      if (mounted) setState(() => error = '请核对余量或重新读取库存后再试');
    }
  }

  @override
  Widget build(BuildContext context) {
    final row = widget.row;
    final places = row['places'] as Map<String, int>;
    final enabled = widget.save != null && !picking;
    return Column(
      children: [
        const Text('收纳标签与盘点 · 仅本人可见'),
        const Text('领用从上往下扣，补货放在首处。盘亏先扣未分批，再按购入顺序扣。'),
        for (final e in places.entries) ...[
          Text('${e.key} · ${e.value} ${row['unit']}'),
          if (row['labels'][e.key] != null)
            Text(row['labels'][e.key].toString().trim()),
          Wrap(
            children: [
              TextButton(
                onPressed: enabled ? () => edit(e.key, '') : null,
                child: Text('从${e.key}移动'),
              ),
              TextButton(
                onPressed: enabled ? () => edit('', e.key) : null,
                child: Text('盘点${e.key}'),
              ),
            ],
          ),
        ],
        TextButton(
          onPressed: enabled ? () => edit('', '') : null,
          child: const Text('盘点新位置'),
        ),
        if (source != null) ...[
          Text(source == '' ? '填写该处实际数量，0 表示清空' : '从 $source 移出'),
          for (final (c, label, maxLength) in [
            (path, '目标位置（房间/柜/层）', 128),
            (number, source == '' ? '实有数量' : '移动数量', 8),
            (box, '箱码', 48),
            (fields, '标签及自定义字段（如 型号：柔软）', 192),
          ])
            TextField(
              controller: c,
              key: ValueKey(label),
              enabled: enabled && !(c == path && locked),
              maxLength: maxLength,
              decoration: InputDecoration(labelText: label),
            ),
          TextButton(
            onPressed: enabled ? choose : null,
            child: const Text('添加收纳照片'),
          ),
          if (photo != null) ...[
            const Text('点照片标记物品'),
            Builder(
              builder: (pinContext) => GestureDetector(
                key: const ValueKey('pin'),
                onTapUp: !enabled
                    ? null
                    : (d) {
                        final size =
                            (pinContext.findRenderObject() as RenderBox).size;
                        if (size.width > 0 && size.height > 0) {
                          setState(() {
                            x = (d.localPosition.dx / size.width).clamp(0, 1);
                            y = (d.localPosition.dy / size.height).clamp(0, 1);
                          });
                        }
                      },
                child: _pin(photo!, x, y),
              ),
            ),
          ],
          if (error != null) Text(error!),
          Wrap(
            children: [
              TextButton(
                onPressed: enabled ? () => setState(() => source = null) : null,
                child: const Text('取消操作'),
              ),
              FilledButton(
                onPressed: enabled ? submit : null,
                child: Text(source == '' ? '确认盘点' : '确认移动'),
              ),
            ],
          ),
        ],
        for (final e in row['events'])
          Text(
            "${e['action']} · 责任人 本人 · ${DateTime.fromMillisecondsSinceEpoch(e['stamp']).toString().substring(0, 16)}\n${_format(e['prior'])} → ${_format(e['distribution'])}",
          ),
      ],
    );
  }

  String _format(String data) {
    final places = Map<String, int>.from(jsonDecode(data));
    return '${places.entries.map((e) => "${e.key} ${e.value}").join("、")}（共 ${places.values.fold<int>(0, (a, b) => a + b)}）';
  }
}

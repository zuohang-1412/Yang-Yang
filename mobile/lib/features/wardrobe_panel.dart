part of 'inventory.dart';

class _Wardrobe extends StatefulWidget {
  const _Wardrobe(this.owner, this.verify, {super.key});
  final String owner;
  final Future<bool> Function() verify;
  @override
  State<_Wardrobe> createState() => _WardrobeState();
}

class _WardrobeState extends State<_Wardrobe> {
  Closet? data;
  String? person, error;
  String season = '春', keyId = const Uuid().v4();
  final size = TextEditingController(), name = TextEditingController();
  final selected = <GarmentRef>{};
  Uint8List? photo, viewed;
  String? viewing;
  Future<void> view(String id) async {
    final who = person!;
    setState(() {
      viewed = null;
      viewing = viewing == id ? null : id;
    });
    if (viewing == null) return;
    try {
      final bytes = await outfitPhoto(widget.owner, widget.verify, who, id);
      if (mounted && viewing == id && person == who) {
        setState(() {
          viewed = bytes;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          error = '无法查看照片';
        });
      }
    }
  }

  bool busy = false;
  @override
  void dispose() {
    size.dispose();
    name.dispose();
    super.dispose();
  }

  void reset() {
    selected.clear();
    viewing = null;
    viewed = null;
    photo = null;
    keyId = const Uuid().v4();
  }

  Future<void> run({
    (String, String)? member,
    (GarmentRef, String, String, String)? assign,
    bool save = false,
    bool pick = false,
  }) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      if (pick) {
        final bytes = await const MethodChannel('yangyang/reminders')
            .invokeMethod<Uint8List>('journalPhoto');
        if (bytes == null || !mounted || !await widget.verify()) return;
        final image = await decodePhoto(bytes, preview: true);
        try {
          photo = (await image.toByteData(format: ui.ImageByteFormat.png))
              ?.buffer
              .asUint8List();
        } finally {
          image.dispose();
        }
        return;
      }
      final next = await wardrobe(
        widget.owner,
        widget.verify,
        member: member,
        assign: assign,
        wear: save ? (keyId, person!, selected.toList(), photo) : null,
      );
      if (!mounted) return;
      data = next;
      person = member?.$1 ?? person ?? next.members.keys.firstOrNull;
      if (member != null) name.clear();
      reset();
    } catch (_) {
      error = '操作未确认，请重新读取衣橱并核对记录';
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = data;
    String label(String id) =>
        '${d!.members[id]} · ${d.members.keys.toList().indexOf(id) + 1}';
    return ExpansionTile(
      title: const Text('家庭衣橱'),
      subtitle: const Text('本机私人记录 · 先在库存批次中为衣物逐件建档'),
      onExpansionChanged: (open) {
        if (open) run();
      },
      children: [
        if (busy) const LinearProgressIndicator(),
        if (error != null) Text(error!),
        if (!busy)
          TextButton(onPressed: () => run(), child: const Text('重新读取衣橱')),
        if (d != null && !busy) ...[
          TextField(
            key: const ValueKey('closetName'),
            controller: name,
            decoration: const InputDecoration(labelText: '衣橱成员昵称'),
          ),
          TextButton(
            onPressed: () {
              if (name.text.trim().isNotEmpty) {
                run(member: (const Uuid().v4(), name.text.trim()));
              }
            },
            child: const Text('添加衣橱成员'),
          ),
          Wrap(
            children: [
              for (final id in d.members.keys)
                ChoiceChip(
                  label: Text(label(id)),
                  selected: person == id,
                  onSelected: (_) => setState(() {
                    person = id;
                    reset();
                  }),
                ),
            ],
          ),
          if (person != null) ...[
            Wrap(
              children: [
                for (final s in ['春', '夏', '秋', '冬', '四季'])
                  ChoiceChip(
                    label: Text(s),
                    selected: season == s,
                    onSelected: (_) => setState(() {
                      season = s;
                      reset();
                    }),
                  ),
              ],
            ),
            TextField(
              key: const ValueKey('closetSize'),
              controller: size,
              decoration: const InputDecoration(labelText: '尺码（留空查看全部尺码）'),
              onChanged: (_) => setState(reset),
            ),
            for (final r in d.units)
              if (r['person'] == person &&
                  (r['season'] == season || r['season'] == '四季') &&
                  (size.text.trim().isEmpty || r['size'] == size.text.trim()))
                CheckboxListTile(
                  title: Text(
                    "${r['name']} · ${r['size']} · 已穿 ${r['uses']} 次",
                  ),
                  value: selected.contains(garmentRef(r)),
                  onChanged: (v) => setState(() {
                    photo = null;
                    keyId = const Uuid().v4();
                    if (v == true) {
                      selected.add(garmentRef(r));
                    } else {
                      selected.remove(garmentRef(r));
                    }
                  }),
                ),
            if (selected.isNotEmpty) ...[
              const Text('本机仅保存穿搭预览（最长边 320 像素），请自行保留原图。'),
              if (photo != null) ...[
                Image.memory(photo!, height: 120),
                TextButton(
                  onPressed: () => setState(() {
                    photo = null;
                  }),
                  child: const Text('移除照片'),
                ),
              ],
              TextButton(
                onPressed: () => run(pick: true),
                child: const Text('选择穿搭照片'),
              ),
              FilledButton(
                onPressed: () => run(save: true),
                child: const Text('记录今日穿搭'),
              ),
            ],
            ExpansionTile(
              key: const PageStorageKey('wardrobeAssignment'),
              title: Text('为${label(person!)}选衣或接收转交'),
              subtitle: Text('先选季节并填写尺码。在家的单件共 ${d.units.length} 件'),
              children: [
                for (final r in d.units)
                  ListTile(
                    title: Text(r['name']),
                    subtitle: Text(
                      r['person'] == null
                          ? '未分配'
                          : "${label(r['person'])} · ${r['season']} · ${r['size']}",
                    ),
                    trailing: TextButton(
                      onPressed: size.text.trim().isEmpty
                          ? null
                          : () => run(
                              assign: (
                                garmentRef(r),
                                person!,
                                season,
                                size.text.trim(),
                              ),
                            ),
                      child: Text(
                        r['person'] == null
                            ? '加入衣橱'
                            : r['person'] == person
                            ? '更新分类'
                            : '转交给当前成员',
                      ),
                    ),
                  ),
              ],
            ),
            Text('${label(person!)}的穿搭历史'),
            for (final h in d.history)
              if (h['person'] == person)
                ListTile(
                  title: Text(h['day']),
                  subtitle: Text(
                    (jsonDecode(h['snapshot']) as List)
                        .map(
                          (r) => "${r['name']} · ${r['season']} · ${r['size']}",
                        )
                        .join('、'),
                  ),
                  trailing: h['pictured'] == 1
                      ? TextButton(
                          onPressed: () => view(h['id']),
                          child: Text(viewing == h['id'] ? '收起照片' : '查看照片'),
                        )
                      : null,
                ),
            if (viewed != null)
              Image.memory(
                viewed!,
                key: const ValueKey('outfitPhoto'),
                fit: BoxFit.contain,
              ),
          ],
        ],
      ],
    );
  }
}

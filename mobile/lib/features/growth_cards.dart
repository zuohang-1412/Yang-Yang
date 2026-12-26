part of 'photo_copies.dart';

typedef CardLines = List<List<List<double>>>;

class _Ink extends CustomPainter {
  final CardLines lines;
  _Ink(this.lines);
  @override
  void paint(Canvas c, Size size) {
    final pen = Paint()
      ..color = const Color(0xffffba24)
      ..strokeWidth = size.width / 85
      ..strokeCap = StrokeCap.round;
    for (final line in lines) {
      Offset point(List<double> p) =>
          Offset(p[0] * size.width, p[1] * size.height);
      for (int i = 1; i < line.length; i++) {
        c.drawLine(point(line[i - 1]), point(line[i]), pen);
      }
    }
  }

  @override
  bool shouldRepaint(_Ink old) => true;
}

Future<Uint8List> paintCard(
  List<Uint8List> photos,
  String birthday,
  String quote,
  String sticker,
  String byline,
  bool vertical,
  CardLines lines,
) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder)
    ..drawColor(const Color(0xfffff4db), ui.BlendMode.src);
  final images = <ui.Image>[];
  try {
    final side = 752 / photos.length;
    for (final (i, src) in photos.indexed) {
      final codec = await ui.instantiateImageCodec(
        src,
        targetWidth: 800,
        allowUpscaling: false,
      );
      try {
        final image = (await codec.getNextFrame()).image;
        images.add(image);
        final box = vertical
            ? Rect.fromLTWH(24, 130 + side * i * 0.62, 752, side * 0.62 - 6)
            : Rect.fromLTWH(24 + side * i, 130, side - 6, 460);
        final size = Size(image.width.toDouble(), image.height.toDouble());
        final scale = applyBoxFit(BoxFit.cover, size, box.size);
        canvas.drawImageRect(
          image,
          Alignment.center.inscribe(scale.source, Offset.zero & size),
          box,
          Paint()..filterQuality = FilterQuality.medium,
        );
      } finally {
        codec.dispose();
      }
    }
    void label(String value, double y, double font, {int max = 1}) {
      final text = TextPainter(
        text: TextSpan(
          text: value,
          style: TextStyle(fontSize: font, color: const Color(0xff382833)),
        ),
        textDirection: TextDirection.ltr,
        maxLines: max,
        ellipsis: '…',
      )..layout(maxWidth: 752);
      text.paint(canvas, Offset(24, y));
      text.dispose();
    }

    label('$sticker  $birthday', 30, 46);
    label(quote, 606, 34, max: 2);
    label(byline, 735, 21);
    _Ink(lines).paint(canvas, const Size.square(800));
    final picture = recorder.endRecording();
    try {
      final output = await picture.toImage(800, 800);
      try {
        return (await output.toByteData(format: ui.ImageByteFormat.png))!.buffer
            .asUint8List();
      } finally {
        output.dispose();
      }
    } finally {
      picture.dispose();
    }
  } finally {
    for (final image in images) {
      image.dispose();
    }
  }
}

String _hash(Object value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

class _CardDraft {
  final author = TextEditingController(text: "家人"),
      birthday = TextEditingController(),
      quote = TextEditingController(),
      recipient = TextEditingController();
  bool picking = false;
  String mode = 'compose', sticker = '★';
  bool vertical = false;
  final stamps = <int, String>{};
  final CardLines lines = [];
  Uint8List? preview, output;
  String get target => _hash(recipient.text.trim());
  List get recipe => [
    birthday.text,
    quote.text,
    sticker,
    vertical,
    lines,
    author.text,
  ];
  void restore(List data) {
    birthday.text = data[0];
    quote.text = data[1];
    sticker = data[2];
    vertical = data[3];
    author.text = data[5];
    lines
      ..clear()
      ..addAll(
        (data[4] as List).map(
          (l) => (l as List).map((p) => (p as List).cast<double>()).toList(),
        ),
      );
  }

  void clear() {
    mode = 'compose';
    preview = null;
    output = null;
    stamps.clear();
  }

  void dispose() {
    author.dispose();
    birthday.dispose();
    quote.dispose();
    recipient.dispose();
  }
}

extension _Cards on _Copies {
  String get keyPrefix =>
      'growth.${_hash([
        widget.owner,
        widget.home.familyId,
        widget.home.member,
        for (final i in selected) [rows[i]['id'], draft.stamps[i]],
      ])}';
  bool get ready =>
      selected.isNotEmpty &&
      selected.every((i) => sources.containsKey(i) && allowed(i));
  void resetCard() {
    epoch++;
    draft.clear();
    sources.clear();
    permissions.clear();
    confirmed = false;
    notice = '';
    busy = false;
  }

  Future<void> make(String action) async {
    final token = ++epoch;
    void guard() {
      if (!active || epoch != token) throw StateError('cancel');
    }

    change(() {
      busy = true;
      notice = '';
      draft.output = null;
    });
    try {
      if (!confirmed || !ready) throw StateError('rights');
      final composing = draft.mode == 'compose';
      if (composing) {
        for (final i in selected) {
          draft.stamps[i] = permissions[i]!.revision;
        }
      }
      Future<void> verify() async {
        for (final i in selected.toList()) {
          guard();
          await request(
            i,
            sources[i]!,
            purpose: 'compose',
            stamp: draft.stamps[i]!,
            allow: true,
          );
          guard();
          if (!composing) {
            await request(
              i,
              sources[i]!,
              stamp: permissions[i]!.revision,
              allow: true,
            );
            guard();
          }
        }
      }

      await verify();
      final key = keyPrefix;
      if (action == 'restore') {
        final data = await vault.read(key: key);
        guard();
        if (data == null) {
          notice = '当前原片和授权下无已存模板';
          return;
        }
        draft.restore(jsonDecode(data));
      }
      final rotationKey = '$key.carousel';
      if (action == 'read') {
        final saved =
            jsonDecode(await vault.read(key: rotationKey) ?? 'null') as List;
        guard();
        if (jsonEncode(saved[1]) !=
            jsonEncode([for (final i in selected) permissions[i]!.revision])) {
          throw StateError('changed');
        }
        draft.restore(saved.first);
      }
      final recipe = jsonEncode(draft.recipe);
      final byline =
          '摄影与制作 · ${draft.author.text.trim().isEmpty ? "家人" : draft.author.text.trim()}';
      final png = !composing && action != 'read'
          ? draft.preview!
          : await paintCard(
              [for (final i in selected) sources[i]!],
              draft.birthday.text,
              draft.quote.text,
              draft.sticker,
              byline,
              draft.vertical,
              draft.lines,
            );
      await verify();
      if (composing) {
        if (action == 'save') await vault.write(key: key, value: recipe);
        guard();
        draft.preview = png;
        notice = action == 'save' ? '模板已保存' : '已恢复模板';
      } else {
        if (action == 'read') {
          draft.preview = png;
          notice = '已验证轮播选择';
        } else {
          final revisions = [
            for (final i in selected) permissions[i]!.revision,
          ];
          if (action == 'carousel') {
            await vault.write(
              key: rotationKey,
              value: jsonEncode([draft.recipe, revisions]),
            );
            guard();
            notice = '已单独选入桌面轮播';
          } else {
            Future<Object?> send(String method, [Object? args]) =>
                widget.destination?.call(method, args) ??
                clipChannel.invokeMethod<Object?>(method, args);
            final saved = await saveMovie(
              choose: () async {
                guard();
                change(() => draft.picking = true);
                try {
                  return await send('pickStories') == true;
                } finally {
                  if (active) {
                    change(() => draft.picking = false);
                  }
                }
              },
              check: verify,
              write: () async {
                guard();
                await send('writeStory', {
                  'name': 'Growth.png',
                  'bytes': png,
                  'append': false,
                });
              },
              finish: (keep) async {
                await send('finishStories', keep);
              },
            );
            guard();
            if (!saved) {
              notice = '已取消，未另存';
              return;
            }
            notice = '已另存 Growth.png · 未发送';
          }
        }
        draft.output = png;
      }
    } catch (_) {
      if (active && epoch == token) {
        resetCard();
        notice = '未完成，请重新核对原片、模板和授权';
      }
    } finally {
      if (active && epoch == token) {
        change(() {
          busy = false;
        });
      }
    }
  }

  Widget cardPage() {
    final editing = draft.mode == 'compose';
    final purpose = editing
        ? '制卡'
        : draft.mode == 'export'
        ? '导出'
        : '轮播';
    void edit(VoidCallback update) => change(() {
      draft.preview = null;
      draft.output = null;
      update();
    });
    void switchTo(String mode) {
      change(() {
        epoch++;
        draft.mode = mode;
        confirmed = false;
        permissions.clear();
        sources.clear();
        draft.output = null;
      });
      load();
    }

    Widget button(String label, VoidCallback? callback) =>
        TextButton(onPressed: busy ? null : callback, child: Text(label));
    return Scaffold(
      appBar: AppBar(title: const Text('成长卡片与拼图')),
      body: !active || draft.picking
          ? const SizedBox()
          : SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    '按顺序选 1–3 张本人已同步原片。相同顺序可恢复最近模板。成品仅含画面、文字与署名，不附原件和位置元数据。',
                  ),
                  if (editing) ...[
                    for (final (i, row) in rows.indexed)
                      CheckboxListTile(
                        title: Text(
                          '原片 ${i + 1} · ${row["date"] ?? row["id"]}',
                        ),
                        value: selected.contains(i),
                        onChanged: busy
                            ? null
                            : (v) => change(() {
                                resetCard();
                                if (v!) {
                                  if (selected.length < 3) selected.add(i);
                                } else {
                                  selected.remove(i);
                                }
                              }),
                      ),
                    button(
                      '核对原片',
                      selected.isEmpty
                          ? null
                          : () {
                              draft.clear();
                              load();
                            },
                    ),
                  ],
                  for (final i in sources.keys) ...[
                    Text('原片 ${i + 1} · ${rows[i]["id"]}'),
                    Image(
                      image: ResizeImage(
                        MemoryImage(sources[i]!),
                        width: 360,
                        height: 360,
                        policy: ResizeImagePolicy.fit,
                      ),
                      height: 110,
                    ),
                    for (final s in permissions[i]!.subjects)
                      button(
                        '${s.name} · ${s.allowed ? "撤回" : "允许"}$purpose',
                        s.allowed || s.eligible
                            ? () => load(index: i, subject: s)
                            : null,
                      ),
                  ],
                  if (!editing && draft.mode == 'export')
                    Text('接收者 · ${draft.recipient.text.trim()}（手填称呼，仅预览）'),
                  CheckboxListTile(
                    title: Text('已核对人物和用途，确认$purpose'),
                    value: confirmed,
                    onChanged: busy || !ready
                        ? null
                        : (v) => change(() {
                            confirmed = v!;
                            draft.output = null;
                          }),
                  ),
                  if (editing && ready && confirmed) ...[
                    TextField(
                      controller: draft.author,
                      enabled: !busy,
                      maxLength: 16,
                      decoration: const InputDecoration(labelText: '成品署名'),
                      onChanged: (_) => edit(() {}),
                    ),
                    TextField(
                      controller: draft.birthday,
                      enabled: !busy,
                      maxLength: 14,
                      decoration: const InputDecoration(labelText: '生日祝福'),
                      onChanged: (_) => edit(() {}),
                    ),
                    TextField(
                      controller: draft.quote,
                      enabled: !busy,
                      maxLength: 36,
                      decoration: const InputDecoration(labelText: '孩子的原话'),
                      onChanged: (_) => edit(() {}),
                    ),
                    Wrap(
                      children: [
                        for (final s in ['★', '♥', '☀', ''])
                          button(
                            s.isEmpty ? '无贴纸' : s,
                            () => edit(() => draft.sticker = s),
                          ),
                        button(
                          draft.vertical ? '改为左右拼图' : '改为上下拼图',
                          () => edit(() => draft.vertical = !draft.vertical),
                        ),
                        button('清除手绘', () => edit(draft.lines.clear)),
                      ],
                    ),
                    const Text('在方框内手绘，预览时叠在同一位置'),
                    LayoutBuilder(
                      builder: (_, box) {
                        List<double> point(Offset p) => [
                          (p.dx / box.maxWidth).clamp(0.0, 1.0),
                          (p.dy / box.maxWidth).clamp(0.0, 1.0),
                        ];
                        return GestureDetector(
                          onPanStart: busy
                              ? null
                              : (e) => edit(() {
                                  if (draft.lines.length < 40) {
                                    draft.lines.add([point(e.localPosition)]);
                                  }
                                }),
                          onPanUpdate: busy
                              ? null
                              : (e) => edit(() {
                                  if (draft.lines.isNotEmpty &&
                                      draft.lines.last.length < 200) {
                                    draft.lines.last.add(
                                      point(e.localPosition),
                                    );
                                  }
                                }),
                          child: ColoredBox(
                            color: const Color(0xff344650),
                            child: CustomPaint(
                              size: Size.square(box.maxWidth),
                              painter: _Ink(draft.lines),
                            ),
                          ),
                        );
                      },
                    ),
                    Wrap(
                      children: [
                        button('保存并预览', () => make('save')),
                        button('恢复模板', () => make('restore')),
                      ],
                    ),
                  ],
                  if (draft.preview != null) ...[
                    Image.memory(draft.preview!),
                    if (editing) ...[
                      TextField(
                        controller: draft.recipient,
                        enabled: !busy,
                        maxLength: 24,
                        decoration: const InputDecoration(labelText: '亲友称呼'),
                        onChanged: (_) => change(() {}),
                      ),
                      button(
                        '预览表情包与接收者',
                        draft.recipient.text.trim().isEmpty
                            ? null
                            : () => switchTo('export'),
                      ),
                      button('单独选择桌面轮播', () => switchTo('carousel')),
                      button('移出轮播', () async {
                        await vault.delete(key: '$keyPrefix.carousel');
                        if (active) change(() => notice = '已移出轮播');
                      }),
                    ] else ...[
                      if (draft.mode == 'export') ...[
                        const Text('请选择本机目录。另存后的副本无法收回，请先检查画面、署名与接收者。'),
                        button(
                          '生成本机表情包',
                          ready && confirmed ? () => make('export') : null,
                        ),
                      ] else ...[
                        button(
                          '选入轮播',
                          ready && confirmed ? () => make('carousel') : null,
                        ),
                        button(
                          '核对轮播选择',
                          ready && confirmed ? () => make('read') : null,
                        ),
                      ],
                      button('返回编辑', () => switchTo('compose')),
                    ],
                  ],
                  if (draft.output != null)
                    Image.memory(
                      draft.output!,
                      key: const ValueKey('card-output'),
                    ),
                  Text(notice),
                  TextButton(
                    onPressed: () => change(resetCard),
                    child: const Text('取消本次操作'),
                  ),
                ],
              ),
            ),
    );
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:pdf/pdf.dart' show PdfPageFormat;
import 'package:pdf/widgets.dart' as pw;
import 'package:material_ui/material_ui.dart';

import '../api/client.g.dart';
import 'identity/data/identity_repository.dart';
import 'growth_movie.dart' show saveMovie;
import 'diary_store.dart' show clipChannel;
import 'reminders.dart' show vault;

part 'growth_cards.dart';
part 'growth_yearbook.dart';

bool candidate(
  Map<String, dynamic> row,
  String owner,
  String family, {
  bool video = false,
}) =>
    row['author'] == owner &&
    row['id'] is String &&
    (video ? row['video'] is String : row['photo'] is String) &&
    (row['journalFamily'] == null || row['journalFamily'] == family) &&
    row['trashedAt'] == null &&
    ![
      'permissions',
      'revoked',
      'viewOnly',
      'preview',
      'exportAllowed',
      'expiresAt',
    ].any(row.containsKey) &&
    (video ||
        row['photoHash'] == null ||
        row['photoHash'] ==
            sha256.convert(utf8.encode(row['photo'])).toString());

Uint8List retouch(Uint8List src, int width, int light, bool mono, bool repair) {
  final dst = Uint8List.fromList(src);
  for (int i = 0; i < src.length; i += 4) {
    final x = i ~/ 4 % width;
    final gray = (src[i] + src[i + 1] + src[i + 2]) ~/ 3;
    for (int c = 0; c < 3; c++) {
      var v = mono ? gray : src[i + c];
      if (repair && x > 0 && x < width - 1) {
        int sample(int j) =>
            mono ? (src[j] + src[j + 1] + src[j + 2]) ~/ 3 : src[j + c];
        final l = sample(i - 4), r = sample(i + 4);
        if ((l - r).abs() < 16 && (v - l).abs() > 96) v = (l + r) ~/ 2;
      }
      dst[i + c] = (v + light).clamp(0, 255);
    }
  }
  return dst;
}

Future<Uint8List> renderCopy(Uint8List src, List<dynamic> options) async {
  final codec = await ui.instantiateImageCodecWithSize(
    await ui.ImmutableBuffer.fromUint8List(src),
    getTargetSize: (w, h) {
      if (w * h > 24000000 || w > 10000 || h > 10000) throw StateError('size');
      final longest = w > h ? w : h;
      return longest <= 1600
          ? ui.TargetImageSize(width: w, height: h)
          : ui.TargetImageSize(
              width: (w * 1600 / longest).ceil(),
              height: (h * 1600 / longest).ceil(),
            );
    },
  );
  final image = (await codec.getNextFrame()).image;
  codec.dispose();
  try {
    final w = image.width, h = image.height;
    if (w * h > 2560000) throw StateError('size');
    final pixels = (await image.toByteData(
      format: ui.ImageByteFormat.rawStraightRgba,
    ))!.buffer.asUint8List();
    final edited = retouch(pixels, w, options[1], options[2], options[3]);
    final buffer = await ui.ImmutableBuffer.fromUint8List(edited);
    final descriptor = ui.ImageDescriptor.raw(
      buffer,
      width: w,
      height: h,
      pixelFormat: ui.PixelFormat.rgba8888,
    );
    final decoder = await descriptor.instantiateCodec();
    final frame = (await decoder.getNextFrame()).image;
    decoder.dispose();
    descriptor.dispose();
    buffer.dispose();
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    final crop = options[0] as int;
    final size = w < h ? w : h;
    canvas.drawImage(
      frame,
      ui.Offset(
        crop < 0 ? 0 : -(w - size) * crop / 2,
        crop < 0 ? 0 : -(h - size) * crop / 2,
      ),
      ui.Paint(),
    );
    final picture = recorder.endRecording();
    final result = await picture.toImage(
      crop < 0 ? w : size,
      crop < 0 ? h : size,
    );
    picture.dispose();
    frame.dispose();
    try {
      return (await result.toByteData(format: ui.ImageByteFormat.png))!.buffer
          .asUint8List();
    } finally {
      result.dispose();
    }
  } finally {
    image.dispose();
  }
}

class PhotoCopies extends StatefulWidget {
  const PhotoCopies({
    super.key,
    required this.owner,
    required this.home,
    required this.repo,
    required this.rows,
    this.cards = false,
    this.yearbook = false,
    this.destination,
  });
  final Future<Object?> Function(String, Object?)? destination;
  final bool cards, yearbook;
  final String owner;
  final LocalFamily home;
  final IdentityRepository repo;
  final List<Map<String, dynamic>> rows;
  @override
  State<PhotoCopies> createState() => _Copies();
}

class _Copies extends State<PhotoCopies> with WidgetsBindingObserver {
  void change(VoidCallback update) => setState(update);
  final book = _Book();
  final draft = _CardDraft();
  final session = IdentityRepository.sessionRevision.value;
  final selected = <int>{};
  final permissions = <int, PhotoPermissions>{};
  final sources = <int, Uint8List>{};
  Timer? timer;
  bool polling = false;
  final pairs = <int, (Uint8List, Uint8List, String)>{};
  int crop = 1, light = 0, epoch = 0;
  bool mono = false, repair = false, busy = false, confirmed = false;
  String notice = '';
  late final rows = widget.rows
      .where((r) => candidate(r, widget.owner, widget.home.familyId))
      .toList();
  bool get active =>
      mounted && session == IdentityRepository.sessionRevision.value;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(stop);
    if (widget.yearbook) IdentityRepository.receiptScope.addListener(stop);
    timer = Timer.periodic(
      const Duration(seconds: 3),
      (_) => widget.yearbook ? checkBook() : poll(),
    );
  }

  void stop() {
    epoch++;
    draft.clear();
    if (widget.yearbook) clearPhotos();
    book.clear();
    if (mounted) {
      setState(() {
        pairs.clear();
        sources.clear();
        permissions.clear();
        confirmed = false;
        busy = false;
        notice = '已中断，请重新核对';
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && !draft.picking) stop();
  }

  @override
  void dispose() {
    if (widget.yearbook) IdentityRepository.receiptScope.removeListener(stop);
    if (widget.yearbook) clearPhotos();
    draft.dispose();
    timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(stop);
    super.dispose();
  }

  Future<PhotoPermissions> request(
    int i,
    Uint8List bytes, {
    String? purpose,
    String stamp = '',
    String subject = '',
    bool allow = false,
  }) async {
    final row = rows[i];
    if (!candidate(row, widget.owner, widget.home.familyId) ||
        base64Encode(bytes) != row['photo']) {
      throw StateError('source');
    }
    return widget.repo
        .authenticatedOwner(
          widget.owner,
          (api, t) => widget.cards || widget.yearbook
              ? api.cardFrame(
                  CardFrame(
                    family: widget.home.familyId,
                    member: widget.home.member,
                    record: row['id'],
                    digest: sha256.convert(bytes).toString(),
                    subject: subject,
                    allow: allow,
                    revision: stamp,
                    mode: widget.yearbook ? "yearbook" : purpose ?? draft.mode,
                    recipient: (purpose ?? draft.mode) == 'export'
                        ? draft.target
                        : '',
                  ),
                  t,
                )
              : api.editPhoto(
                  MovieFrame(
                    family: widget.home.familyId,
                    member: widget.home.member,
                    record: row['id'],
                    digest: sha256.convert(bytes).toString(),
                    subject: subject,
                    allow: allow,
                    revision: stamp,
                  ),
                  t,
                ),
        )
        .timeout(const Duration(seconds: 6));
  }

  Future<void> poll() async {
    if ((widget.cards && busy) || !active || polling || sources.isEmpty) return;
    polling = true;
    final token = epoch;
    try {
      for (final entry in sources.entries.toList()) {
        final i = entry.key;
        final updated = await request(i, entry.value);
        if (!active || epoch != token) return;
        if (widget.cards && draft.mode != 'compose') {
          await request(
            i,
            entry.value,
            purpose: 'compose',
            stamp: draft.stamps[i]!,
            allow: true,
          );
        }
        if (updated.revision != permissions[i]?.revision) {
          throw StateError('changed');
        }
      }
    } catch (_) {
      if (active && token == epoch) stop();
    } finally {
      polling = false;
    }
  }

  Future<void> load({int? index, PhotoSubject? subject}) async {
    final token = ++epoch;
    final stamp = permissions[index]?.revision;
    setState(() {
      busy = true;
      confirmed = false;
      pairs.clear();
      draft.output = null;
      notice = '';
    });
    if (index == null) {
      sources.clear();
      permissions.clear();
    }
    for (final i in index == null ? selected.toList() : [index]) {
      try {
        final encoded = rows[i]['photo'] as String;
        if (encoded.length > 5600000) throw StateError('size');
        final bytes = base64Decode(encoded);
        final p = await request(
          i,
          bytes,
          stamp: stamp ?? '',
          subject: subject?.key ?? '',
          allow: subject != null && !subject.allowed,
        );
        if (!active || token != epoch) break;
        final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
        try {
          final info = await ui.ImageDescriptor.encoded(buffer);
          try {
            if (info.width * info.height > 24000000 ||
                info.width > 10000 ||
                info.height > 10000) {
              throw StateError('size');
            }
          } finally {
            info.dispose();
          }
        } finally {
          buffer.dispose();
        }
        if (!active || token != epoch) break;
        if (widget.cards && draft.preview != null) {
          await request(
            i,
            bytes,
            purpose: 'compose',
            stamp: draft.stamps[i]!,
            allow: true,
          );
          if (!active || token != epoch) break;
        }
        permissions[i] = p;
        sources[i] = bytes;
      } catch (_) {
        if (!active || token != epoch) break;
        if (widget.cards) {
          stop();
          break;
        }
        sources.remove(i);
        permissions.remove(i);
        notice = '部分原片暂不可用，请核对权限、大小和同步状态。';
      }
    }
    if (active) setState(() => busy = false);
  }

  bool allowed(int i) =>
      permissions[i]?.subjects.every((s) => s.eligible && s.allowed) ?? false;

  Future<void> run(bool restore) async {
    final token = ++epoch;
    void guard() {
      if (!active || token != epoch) throw StateError('cancel');
    }

    final settings = [crop, light, mono, repair];
    setState(() {
      busy = true;
      pairs.clear();
      draft.output = null;
      notice = '';
    });
    int failures = 0;
    for (final i in selected.toList()) {
      try {
        guard();
        final row = rows[i];
        final id = row['id'] as String;
        final src = sources[i]!;
        if (!allowed(i)) throw StateError('protected');
        final stamp = permissions[i]!.revision;
        final hash = sha256.convert(src).toString();
        final home = widget.home;
        final key =
            'copy.${sha256.convert(utf8.encode(jsonEncode([widget.owner, home.familyId, home.member, id, hash, stamp])))}';
        Future<void> verify() async {
          guard();
          final p = await request(i, src, stamp: stamp, allow: true);
          guard();
          if (p.revision != stamp ||
              p.subjects.any((s) => !s.eligible || !s.allowed)) {
            throw StateError('protected');
          }
        }

        await verify();
        final recipe = restore
            ? jsonDecode(await vault.read(key: key) ?? 'null') as List
            : settings;
        guard();
        final output = await renderCopy(src, recipe);
        await verify();
        if (!restore) await vault.write(key: key, value: jsonEncode(recipe));
        guard();
        pairs[i] = (
          src,
          output,
          '编辑副本 · 本机处理 · 非 AI · 非合成${recipe[0] < 0 ? '' : ' · 方裁'} · 亮度 ${recipe[1]}${recipe[2] ? ' · 黑白' : ''}${recipe[3] ? ' · 亮暗点修复' : ''}',
        );
      } catch (_) {
        failures++;
        sources.remove(i);
        permissions.remove(i);
        if (!active || token != epoch) break;
      }
    }
    if (active) {
      setState(() {
        busy = false;
        if (token == epoch) {
          notice = '成功 ${pairs.length} 张，未完成 $failures 张。未完成时请核对原片权限或已存副本。';
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) => widget.yearbook
      ? yearbookPage()
      : widget.cards
      ? cardPage()
      : Scaffold(
          appBar: AppBar(title: const Text('原片与编辑副本')),
          body: !active
              ? const SizedBox()
              : SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        '每批最多三张本人已同步原片，单张最多 4 MB、2400 万像素，副本长边最多 1600 像素。每张保留最近一份本机编辑设置，回看时联网核权。',
                      ),
                      for (final (i, row) in rows.indexed)
                        CheckboxListTile(
                          title: Text(
                            '原片 ${i + 1} · ${row["date"] ?? row["id"]}',
                          ),
                          value: selected.contains(i),
                          onChanged: busy
                              ? null
                              : (v) => setState(() {
                                  pairs.clear();
                                  sources.clear();
                                  permissions.clear();
                                  confirmed = false;
                                  epoch++;
                                  if (v! && selected.length >= 3) {
                                    notice = '每批最多三张';
                                    return;
                                  }
                                  v ? selected.add(i) : selected.remove(i);
                                }),
                        ),
                      TextButton(
                        onPressed: busy || selected.isEmpty
                            ? null
                            : () => load(),
                        child: const Text('核对原片'),
                      ),
                      for (final entry in sources.entries) ...[
                        Text('原片 ${entry.key + 1} · 左侧全幅，右侧取景'),
                        Row(
                          children: [
                            Expanded(
                              child: Image(
                                image: ResizeImage(
                                  MemoryImage(entry.value),
                                  width: 480,
                                  height: 480,
                                  policy: ResizeImagePolicy.fit,
                                ),
                                fit: BoxFit.contain,
                              ),
                            ),
                            Expanded(
                              child: AspectRatio(
                                aspectRatio: 1,
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    Image(
                                      image: ResizeImage(
                                        MemoryImage(entry.value),
                                        width: 480,
                                        height: 480,
                                        policy: ResizeImagePolicy.fit,
                                      ),
                                      fit: crop < 0
                                          ? BoxFit.contain
                                          : BoxFit.cover,
                                      alignment: Alignment(
                                        (crop - 1).toDouble(),
                                        (crop - 1).toDouble(),
                                      ),
                                    ),
                                    if (crop >= 0)
                                      CustomPaint(painter: _Thirds()),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                        for (final subject in permissions[entry.key]!.subjects)
                          TextButton(
                            onPressed:
                                busy || (!subject.eligible && !subject.allowed)
                                ? null
                                : () =>
                                      load(index: entry.key, subject: subject),
                            child: Text(
                              '${subject.name} · ${subject.allowed
                                  ? "撤回编辑"
                                  : subject.eligible
                                  ? "允许编辑"
                                  : "无权确认"}',
                            ),
                          ),
                      ],
                      const Text('取景时让主体靠近三分线，给视线方向留白。方形裁剪沿长边取景。'),
                      Wrap(
                        children: [
                          for (final (i, name) in [
                            '保留全幅',
                            '左或上',
                            '居中',
                            '右或下',
                          ].indexed)
                            ChoiceChip(
                              label: Text(name),
                              selected: crop == i - 1,
                              onSelected: busy
                                  ? null
                                  : (_) => setState(() => crop = i - 1),
                            ),
                        ],
                      ),
                      Text('调光 $light'),
                      Slider(
                        value: light.toDouble(),
                        min: -60,
                        max: 60,
                        divisions: 12,
                        onChanged: busy
                            ? null
                            : (v) => setState(() => light = v.round()),
                      ),
                      CheckboxListTile(
                        title: const Text('黑白滤镜'),
                        value: mono,
                        onChanged: busy
                            ? null
                            : (v) => setState(() => mono = v!),
                      ),
                      CheckboxListTile(
                        title: const Text('修复孤立亮暗点'),
                        value: repair,
                        onChanged: busy
                            ? null
                            : (v) => setState(() => repair = v!),
                      ),
                      CheckboxListTile(
                        title: const Text('已查看原片，确认人物标记完整，仅处理授权齐全的照片'),
                        value: confirmed,
                        onChanged: busy || !sources.keys.any(allowed)
                            ? null
                            : (v) => setState(() => confirmed = v!),
                      ),
                      if (busy)
                        TextButton(onPressed: stop, child: const Text('中断处理'))
                      else
                        Wrap(
                          children: [
                            for (final restore in [false, true])
                              TextButton(
                                onPressed: confirmed && selected.isNotEmpty
                                    ? () => run(restore)
                                    : null,
                                child: Text(restore ? '回看副本' : '保存并对照'),
                              ),
                          ],
                        ),
                      Text(notice),
                      for (final entry in pairs.entries) ...[
                        Text('纪实原片 ${entry.key + 1} · ${entry.value.$3}'),
                        Row(
                          children: [
                            Expanded(
                              child: Image(
                                image: ResizeImage(
                                  MemoryImage(entry.value.$1),
                                  width: 800,
                                  height: 800,
                                  policy: ResizeImagePolicy.fit,
                                ),
                              ),
                            ),
                            Expanded(child: Image.memory(entry.value.$2)),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
        );
}

class _Thirds extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final line = Paint()..color = const Color(0x99ffffff);
    for (final f in [1 / 3, 2 / 3]) {
      canvas.drawLine(
        Offset(size.width * f, 0),
        Offset(size.width * f, size.height),
        line,
      );
      canvas.drawLine(
        Offset(0, size.height * f),
        Offset(size.width, size.height * f),
        line,
      );
    }
  }

  @override
  bool shouldRepaint(_Thirds oldDelegate) => false;
}

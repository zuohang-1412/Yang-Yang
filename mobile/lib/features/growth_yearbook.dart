part of 'photo_copies.dart';

class YearPage {
  const YearPage(
    this.person,
    this.day,
    this.source,
    this.credit, {
    this.photo,
    this.quote = '',
  });
  final String person, day, source, credit, quote;
  final int? photo;
  int get year => int.parse(day.substring(0, 4));
}

List<YearPage> yearPages(
  Iterable<YearPage> items,
  String person,
  int year,
  bool compare,
) {
  final seen = <String>{};
  final sorted =
      items
          .where(
            (p) =>
                p.person == person &&
                (p.year == year || compare && p.year == year - 1),
          )
          .toList()
        ..sort((a, b) => a.day.compareTo(b.day));
  return sorted.where((p) => seen.add(p.source)).toList();
}

int _byDate(YearPage a, YearPage b) {
  final day = a.day.compareTo(b.day);
  if (day != 0) return day;
  final source = a.source.compareTo(b.source);
  return source != 0 ? source : (a.photo ?? -1).compareTo(b.photo ?? -1);
}

List<YearPage> bookRange(
  Iterable<YearPage> pages,
  String person,
  String start,
  String end,
) {
  final seen = <String>{};
  final sorted =
      pages
          .where(
            (p) =>
                p.person == person &&
                p.day.compareTo(start) >= 0 &&
                p.day.compareTo(end) <= 0,
          )
          .toList()
        ..sort(_byDate);
  return sorted.where((p) => seen.add(p.source)).toList();
}

class _Book {
  String? start, end;
  bool get timed => mode == '按时间整理';

  final pages = <YearPage>[], chosen = <YearPage>[];
  final names = <String, String>{};
  String? person;
  int? year;
  String mode = '照片书';
  void clear() {
    mode = '照片书';
    start = end = null;
    pages.clear();
    chosen.clear();
    names.clear();
    person = null;
    year = null;
  }
}

extension _Yearbook on _Copies {
  ImageProvider thumb(Uint8List data) =>
      ResizeImage(MemoryImage(data), width: 480);
  void forgetPhoto(int? i) {
    final bytes = sources.remove(i);
    if (bytes != null) unawaited(thumb(bytes).evict());
  }

  void clearPhotos() {
    for (final i in sources.keys.toList()) {
      forgetPhoto(i);
    }
  }

  Future<List<StoryItem>> stories() async =>
      (await widget.repo
              .authenticatedOwner(
                widget.owner,
                (api, t) => api.familyStories(t),
              )
              .timeout(const Duration(seconds: 6)))
          .items
          .where(
            (s) =>
                !s.closed &&
                s.mine.isNotEmpty &&
                s.target.person.startsWith('member:${widget.home.familyId}:'),
          )
          .toList();
  String by(StoryItem s) => s.primary
      ? s.target.parent
      : s.target.elder.split(' · ').take(2).join(' · ');

  Future<void> readBook([int? index, PhotoSubject? subject]) async {
    final token = ++epoch;
    final revision = permissions[index]?.revision;
    if (book.timed && index != null && subject != null) {
      change(() {
        busy = true;
      });
      try {
        final next = await request(
          index,
          base64Decode(rows[index]['photo']),
          stamp: revision!,
          subject: subject.key,
          allow: !subject.allowed,
        );
        if (!active || epoch != token) return;
        permissions[index] = next;
        await verifyBook(token);
        if (active && epoch == token) {
          change(() {
            busy = false;
            notice = '已更新年册授权';
          });
        }
      } catch (_) {
        if (active && epoch == token) stop();
      }
      return;
    }
    change(() {
      busy = true;
      notice = '';
      book.clear();
      clearPhotos();
      permissions.clear();
    });
    try {
      final author = (await widget.repo.authenticatedOwner(
        widget.owner,
        (api, t) => api.myProfile(t),
      )).nickname;
      final items = await stories();
      if (!active || epoch != token) return;
      for (final s in items) {
        book.names[s.target.person] = s.target.child.substring(
          0,
          s.target.child.lastIndexOf(' · '),
        );
        book.pages.add(
          YearPage(
            s.target.person,
            s.day,
            'event:${s.event}',
            by(s),
            quote: s.mine,
          ),
        );
      }
      int skipped = 0;
      for (final (i, row) in rows.indexed) {
        if (!active || epoch != token) return;
        try {
          final date = yearbookDay(
            (row['occurredAt'] ?? row['time']).toString(),
          );
          if ((row['photo'] as String).length > 5600000) {
            throw StateError('source');
          }
          final bytes = base64Decode(row['photo']);
          final update = i == index && subject != null;
          final p = await request(
            i,
            bytes,
            stamp: update ? revision! : '',
            subject: update ? subject.key : '',
            allow: update && !subject.allowed,
          );
          if (!active || epoch != token) return;
          permissions[i] = p;
          for (final who in p.subjects) {
            if (!(row['journalPeople'] is Map &&
                    (row['journalPeople'] as Map).containsKey(who.key)) &&
                row['memberKey'] != who.key) {
              continue;
            }
            book.names.putIfAbsent(who.key, () => who.name);
            book.pages.add(
              YearPage(
                who.key,
                date,
                'photo:${sha256.convert(bytes)}',
                author,
                photo: i,
              ),
            );
          }
        } catch (_) {
          skipped++;
        }
      }
      if (active && epoch == token) {
        change(() {
          busy = false;
          notice = skipped > 0 ? '有 $skipped 张照片无法核对，已跳过' : '已核对本人素材';
        });
      }
    } catch (_) {
      if (active && epoch == token) stop();
    }
  }

  Future<void> verifyBook(int token) async {
    void guard() {
      if (!active || epoch != token) throw StateError('changed');
    }

    guard();
    final items = await stories();
    guard();
    final removed = <YearPage>[];
    // 整轮通过后再更新版本，避免旧轮询迟到覆盖新选择。
    final changed = <int, PhotoPermissions>{};
    for (final page in book.chosen.toList()) {
      final i = page.photo;
      if (i == null) {
        if (!items.any(
          (s) =>
              'event:${s.event}' == page.source &&
              s.target.person == page.person &&
              s.day == page.day &&
              by(s) == page.credit &&
              s.mine == page.quote,
        )) {
          removed.add(page);
        }
      } else {
        final p = await request(
          i,
          sources[i]!,
          stamp: book.timed ? '' : permissions[i]!.revision,
        );
        guard();
        if (permissions[i]!.revision != p.revision ||
            !p.subjects.any((s) => s.key == page.person) ||
            !p.subjects.every((s) => s.allowed && s.eligible)) {
          changed[i] = p;
          removed.add(page);
        }
      }
    }
    guard();
    if (removed.isNotEmpty) {
      if (book.timed) {
        change(() {
          epoch++;
          busy = false;
          permissions.addAll(changed);
          for (final p in removed) {
            book.chosen.remove(p);
            if (p.photo == null) {
              book.pages.remove(p);
            } else {
              forgetPhoto(p.photo);
            }
          }
          notice = '已中断，移除 ${removed.length} 项失效素材，请核对封面后再导出';
        });
      }
      throw StateError('changed');
    }
  }

  Future<void> checkBook() async {
    if ((busy && !draft.picking) || polling || book.chosen.isEmpty) return;
    final token = epoch;
    polling = true;
    try {
      await verifyBook(token);
    } catch (_) {
      if (active && epoch == token) stop();
    } finally {
      polling = false;
    }
  }

  String get bookTitle {
    final scope = book.timed
        ? '${book.start} 至 ${book.end}'
        : '${book.year} · ${book.mode}';
    return '${book.names[book.person]} · $scope · ${book.chosen.length} 件回忆';
  }

  Future<void> printBook() async {
    final token = ++epoch;
    change(() {
      busy = true;
      notice = '';
    });
    Future<void> check() => verifyBook(token);
    Future<Object?> send(String method, [Object? args]) =>
        widget.destination?.call(method, args) ??
        clipChannel.invokeMethod<Object?>(method, args);
    try {
      await check();
      final pdf = await yearbookPdf(
        bookTitle,
        List.of(book.chosen),
        Map.of(sources),
        section,
        () {
          if (!active || epoch != token) {
            throw StateError('changed');
          }
        },
      );
      final saved = await saveMovie(
        check: check,
        choose: () async {
          draft.picking = true;
          try {
            return await send('pickStories') == true;
          } finally {
            draft.picking = false;
          }
        },
        write: () async {
          await send('writeStory', {
            'name': 'Copy.pdf',
            'bytes': pdf,
            'append': false,
          });
        },
        finish: (keep) async {
          await send('finishStories', keep);
        },
      );
      if (active && token == epoch) {
        change(() {
          busy = false;
          notice = saved ? '已另存 Copy.pdf，未发送' : '已取消，未另存';
        });
      }
    } catch (_) {
      if (active && epoch == token) stop();
    }
  }

  String section(YearPage p) => switch (book.mode) {
    '月度片段' => p.day.substring(0, 7),
    '往年对比' => '${p.year} 年',
    _ => '',
  };
  void resetBook() {
    epoch++;
    book.chosen.clear();
    clearPhotos();
    notice = '';
  }

  // 候选列表可能已过时。显示首图或调整封面前重查全部选材。
  Future<void> selectPage(YearPage page, bool add) => editBook(() {
    final chosen = book.chosen;
    if (add) {
      chosen.add(page);
      final i = page.photo;
      if (i != null) {
        final bytes = base64Decode(rows[i]['photo']);
        if ('photo:${sha256.convert(bytes)}' != page.source) {
          throw StateError('changed');
        }
        sources[i] = bytes;
      }
      if (book.timed) {
        chosen.sort(_byDate);
      } else if (book.mode != '照片书') {
        chosen.sort((a, b) => a.day.compareTo(b.day));
      }
    } else {
      chosen.remove(page);
      forgetPhoto(page.photo);
    }
  });

  Future<void> editBook(VoidCallback edit) async {
    final token = ++epoch;
    change(() {
      busy = true;
      notice = '';
    });
    try {
      edit();
      if (book.chosen.isNotEmpty) {
        await verifyBook(token);
      }
      if (active && token == epoch) {
        change(() {
          busy = false;
        });
      }
    } catch (_) {
      if (active && token == epoch) {
        stop();
      }
    }
  }

  Widget yearbookPage() {
    final days =
        book.pages
            .where((p) => p.person == book.person)
            .map((p) => p.day)
            .toSet()
            .toList()
          ..sort();
    final candidates = book.timed
        ? bookRange(
            book.pages,
            book.person ?? '',
            book.start ?? '~',
            book.end ?? '',
          )
        : yearPages(
            book.pages,
            book.person ?? '',
            book.year ?? 0,
            book.mode == '往年对比',
          );
    final chosen = book.chosen;
    final ready =
        chosen.isNotEmpty &&
        (book.mode != '往年对比' || chosen.map((p) => p.year).toSet().length == 2);
    return Scaffold(
      appBar: AppBar(title: const Text('成长年册')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('仅选本人讲述和逐人允许的照片。第一项作封面。离开后不保存，撤权无法收回已另存的文件。'),
            TextButton(
              onPressed: busy || !active ? null : () => readBook(),
              child: const Text('核对本人素材'),
            ),
            if (notice.isNotEmpty) Text(notice),
            if (busy) const LinearProgressIndicator(),
            if (!busy) ...[
              Wrap(
                children: [
                  for (final e in book.names.entries)
                    ChoiceChip(
                      label: Text(
                        '${e.value} · ${e.key.substring(e.key.length - 6)}',
                      ),
                      selected: book.person == e.key,
                      onSelected: (_) => change(() {
                        resetBook();
                        book.person = e.key;
                        book.year = null;
                        book.start = book.end = null;
                      }),
                    ),
                ],
              ),
              if (!book.timed)
                Wrap(
                  children: [
                    for (final y
                        in book.pages
                            .where((p) => p.person == book.person)
                            .map((p) => p.year)
                            .toSet())
                      ChoiceChip(
                        label: Text('$y 年'),
                        selected: book.year == y,
                        onSelected: (_) => change(() {
                          resetBook();
                          book.year = y;
                        }),
                      ),
                  ],
                ),
              Wrap(
                children: [
                  for (final mode in ['照片书', '月度片段', '往年对比', '按时间整理'])
                    ChoiceChip(
                      label: Text(mode),
                      selected: book.mode == mode,
                      onSelected: (_) => change(() {
                        resetBook();
                        book.mode = mode;
                      }),
                    ),
                ],
              ),
              if (book.timed && days.isNotEmpty) ...[
                const Text('按素材日期选起止日，含首尾。带时区的照片按北京时间。勾选故事和照片后自动排序，选齐后可上移调整。'),
                for (final first in [true, false])
                  Wrap(
                    children: [
                      for (final day in days)
                        ChoiceChip(
                          label: Text('${first ? "从" : "至"} $day'),
                          selected: (first ? book.start : book.end) == day,
                          onSelected: (_) => change(() {
                            resetBook();
                            if (first) {
                              book.start = day;
                            } else {
                              book.end = day;
                            }
                          }),
                        ),
                    ],
                  ),
                if (book.start != null &&
                    book.end != null &&
                    book.start!.compareTo(book.end!) > 0)
                  const Text('结束日应晚于或等于开始日'),
              ],
              for (final p in candidates) ...[
                CheckboxListTile(
                  title: Text('${p.day} · ${p.credit}'),
                  subtitle: Text(
                    p.photo == null ? p.quote : '原片 ${p.photo! + 1}',
                  ),
                  value: chosen.contains(p),
                  onChanged: p.photo != null && !allowedBook(p.photo!)
                      ? null
                      : (v) => selectPage(p, v == true),
                ),
                if (p.photo != null)
                  for (final s in permissions[p.photo]!.subjects)
                    TextButton(
                      onPressed: s.eligible || s.allowed
                          ? () => readBook(p.photo, s)
                          : null,
                      child: Text(
                        '${s.name} · ${s.allowed ? "撤回" : "允许"}年册及打印',
                      ),
                    ),
              ],
              if (book.timed && sources.isNotEmpty)
                TextButton(
                  onPressed: () => editBook(() {
                    chosen.removeWhere((p) => p.photo != null);
                    clearPhotos();
                  }),
                  child: const Text('只留文字'),
                ),
              Text('已选 ${chosen.length} 件回忆'),
              if (book.mode == '往年对比' && !ready) const Text('本年和上一年各选至少一项'),
              for (final (i, p) in chosen.indexed) ...[
                if (i == 0) ...[const Text('封面'), Text(bookTitle)],
                if (section(p).isNotEmpty) Text(section(p)),
                if (p.photo != null)
                  Image(image: thumb(sources[p.photo]!), height: 160),
                Text('${yearbookCredit(p)} ${p.quote}'),
                if (i > 0 && section(chosen[i - 1]) == section(p))
                  TextButton(
                    onPressed: () => editBook(() {
                      chosen.insert(i - 1, chosen.removeAt(i));
                    }),
                    child: const Text('上移'),
                  ),
              ],
              FilledButton(
                onPressed: ready ? printBook : null,
                child: const Text('单独导出打印稿'),
              ),
            ],
            if (busy || chosen.isNotEmpty)
              TextButton(onPressed: stop, child: const Text('取消并清空')),
          ],
        ),
      ),
    );
  }

  bool allowedBook(int i) =>
      permissions[i]!.subjects.every((s) => s.eligible && s.allowed);
}

String yearbookDay(String raw) {
  final date = DateTime.parse(raw);
  // 无时区的日记沿用记录日。带时区的时刻与讲述日期统一按北京时间。
  return (date.isUtc ? date.add(const Duration(hours: 8)) : date)
      .toIso8601String()
      .substring(0, 10);
}

String yearbookCredit(YearPage page) =>
    '${page.day} · ${page.photo == null ? "讲述" : "记录"} · ${page.credit}';

// A4 整页重新绘制，首项兼作封面。只写像素，不附原图或记录标识。
Future<Uint8List> yearbookPdf(
  String title,
  List<YearPage> pages,
  Map<int, Uint8List> photos,
  String Function(YearPage) section,
  void Function() guard,
) async {
  final doc = pw.Document();
  for (final (index, page) in pages.indexed) {
    guard();
    final recorder = ui.PictureRecorder();
    final c = Canvas(recorder)
      ..drawColor(const Color(0xfffdfaf3), BlendMode.src);
    void label(
      String value,
      double y,
      double font,
      double height, {
      int color = 0xff233d39,
    }) {
      final text = TextPainter(
        text: TextSpan(
          text: value,
          style: TextStyle(color: Color(color), fontSize: font, height: 1.4),
        ),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: 1360);
      try {
        if (text.height > height) {
          throw StateError('文字超出页面');
        }
        text.paint(c, Offset(120, y));
      } finally {
        text.dispose();
      }
    }

    try {
      label(title, 110, 56, 250);
      label(
        [
          if (index == 0) '封面',
          if (section(page).isNotEmpty) section(page),
          '${index + 1} / ${pages.length}',
        ].join('    ·    '),
        370,
        38,
        90,
        color: 0xff91512d,
      );
      c.drawRect(
        const Rect.fromLTWH(120, 470, 1360, 4),
        Paint()..color = const Color(0xffbe8053),
      );
      if (page.photo != null) {
        final buffer = await ui.ImmutableBuffer.fromUint8List(
          photos[page.photo]!,
        );
        try {
          final desc = await ui.ImageDescriptor.encoded(buffer);
          try {
            if (desc.width * desc.height > 24000000 ||
                desc.width > 10000 ||
                desc.height > 10000) {
              throw StateError('size');
            }
            final codec = await desc.instantiateCodec(
              targetWidth: desc.width.clamp(1, 1360),
            );
            try {
              final image = (await codec.getNextFrame()).image;
              try {
                final size = Size(
                  image.width.toDouble(),
                  image.height.toDouble(),
                );
                final fit = applyBoxFit(
                  BoxFit.contain,
                  size,
                  const Size(1360, 1360),
                );
                c.drawImageRect(
                  image,
                  Offset.zero & size,
                  Alignment.center.inscribe(
                    fit.destination,
                    const Rect.fromLTWH(120, 510, 1360, 1360),
                  ),
                  Paint()..filterQuality = FilterQuality.high,
                );
              } finally {
                image.dispose();
              }
            } finally {
              codec.dispose();
            }
          } finally {
            desc.dispose();
          }
        } finally {
          buffer.dispose();
        }
      } else {
        label(page.quote.replaceAll(RegExp(r'\s+'), ' '), 610, 54, 1260);
      }
      label(yearbookCredit(page), 1930, 42, 270);
      guard();
      final picture = recorder.endRecording();
      try {
        final image = await picture.toImage(1600, 2263);
        try {
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          final png = pw.MemoryImage(bytes!.buffer.asUint8List());
          doc.addPage(
            pw.Page(
              pageFormat: PdfPageFormat.a4,
              margin: pw.EdgeInsets.zero,
              build: (_) => pw.Image(png, fit: pw.BoxFit.contain),
            ),
          );
        } finally {
          image.dispose();
        }
      } finally {
        picture.dispose();
      }
    } finally {
      if (recorder.isRecording) {
        recorder.endRecording().dispose();
      }
    }
  }
  guard();
  return doc.save();
}

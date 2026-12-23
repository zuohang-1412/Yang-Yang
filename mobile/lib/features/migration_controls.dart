part of 'reminders.dart';

class _MovePlan {
  final NasStore target;
  final String grant;
  final items = <MoveEntry>[];
  final sizes = <String, int>{};
  _MovePlan(this.target, this.grant);
  String get id => sha256
      .convert(
        utf8.encode(
          jsonEncode([
            target.folder.toString(),
            target.user,
            grant,
            for (final e in items)
              [e.row['version'], sourceKey(e.row, e.ref.kind), e.ref.encode()],
          ]),
        ),
      )
      .toString();
  int get total => sizes.values.fold(0, (a, b) => a + b);
}

extension _Migration on _NasState {
  Future<String> grantVersion() async =>
      await vault.read(key: parent.key('迁移授权')) ?? 'initial';

  Future<bool> live(_MovePlan p, {bool rows = true}) async {
    if (!active ||
        locked ||
        !await trusted() ||
        await grantVersion() != p.grant) {
      return false;
    }
    for (final kind in p.items.map((e) => e.ref.kind).toSet()) {
      if (!await permitted(kind)) return false;
    }
    if (rows) {
      for (final e in p.items) {
        if (!await nasEligible(owner, e.row)) return false;
      }
    }
    return active && !locked;
  }

  Future<Uint8List> source(Map<String, dynamic> row, String kind) async {
    if (kind == '照片') return photo(row);
    final bytes = BytesBuilder(copy: false);
    await sendNasClip(owner, row, (b) async => bytes.add(b));
    return bytes.takeBytes();
  }

  Iterable<Uint8List> chunks(Uint8List bytes) sync* {
    const chunk = 1048576;
    for (int i = 0; i < bytes.length; i += chunk) {
      yield Uint8List.sublistView(bytes, i, (i + chunk).clamp(0, bytes.length));
    }
  }

  Future<void> migrate(String action) async {
    final previous = plan;
    changeMove('正在核对原件', true);
    resetReport();
    plan = null;
    try {
      final target = NasStore(
        Uri.parse(address.text.trim()),
        user.text,
        secret.text,
      );
      final p = _MovePlan(target, await grantVersion());
      if (entries.isEmpty ||
          entries.length + retained.length != inventory.length) {
        throw StateError('missing');
      }
      for (final e in entries.toList()) {
        if (!await permitted(e.kind) || !await nasEligible(owner, e.row)) {
          return clear();
        }
        final bytes = await source(e.row, e.kind);
        final item = inventory.singleWhere(
          (r) => r.row == e.row && r.kind == e.kind,
        );
        if (bytes.length != item.size ||
            sha256.convert(bytes).toString() != item.hash) {
          throw const FormatException();
        }
        final parts = <String>[];
        for (final b in chunks(bytes)) {
          final digest = sha256.convert(b).toString();
          parts.add(digest);
          p.sizes[target.block(owner, e.kind, digest)] = b.length;
        }
        p.items.add((
          row: e.row,
          preview: e.preview,
          ref: Original(
            target.folder.toString(),
            e.kind,
            item.hash!,
            bytes.length,
            parts,
          ),
        ));
      }
      final id = p.id;
      Future<bool> guard() => live(p);
      if (!await guard()) return clear();
      if (action != '预览迁移' && action != '预览清理影响' && previous?.id != id) {
        throw StateError('changed');
      }
      final clean = action.contains('清理');
      final done = await completedParts(owner, id);
      final pending = <String, String?>{};
      if (!clean) {
        for (final entry in p.sizes.entries) {
          try {
            final b = await target.request(
              'GET',
              entry.key,
              entry.value,
              guard,
            );
            if (b.length != entry.value) throw const FormatException();
          } on NasMissing {
            pending[entry.key] = null;
          } on Damaged catch (e) {
            if (e.tag == null || !e.tag!.startsWith('"')) rethrow;
            pending[entry.key] = e.tag;
          }
        }
        final needed = pending.keys.fold<int>(0, (sum, k) => sum + p.sizes[k]!);
        final free = await target.available(guard);
        if (action == '预览迁移') {
          if (free >= needed) plan = p;
          status =
              '${target.folder} · 可用 $free 字节 · 需写 $needed 字节 · 已核实断点 ${done.where((k) => !pending.containsKey(k)).length} 块\n${p.items.length} 条引用 · 去重 ${p.total} 字节\n${[for (final (i, e) in p.items.indexed) "#${i + 1} ${e.ref.kind} · ${e.ref.size} 字节 · ${e.ref.hash.substring(0, 12)}"].join("\n")}${free < needed ? "\n空间不足，未复制" : ""}';
          return;
        }
        if (free < needed) throw NoSpace();
        await startMove(owner, id, p.items, p.grant);
        for (final e in p.items) {
          final bytes = await source(e.row, e.ref.kind);
          for (final b in chunks(bytes)) {
            final key = target.block(
              owner,
              e.ref.kind,
              sha256.convert(b).toString(),
            );
            if (!pending.containsKey(key)) continue;
            await target.request(
              'PUT',
              key,
              65536,
              guard,
              body: b,
              replace: pending.remove(key),
            );
            final back = await target.request('GET', key, b.length, guard);
            if (!listEquals(back, b)) throw const FormatException();
            await completedParts(owner, id, add: key);
          }
        }
        if (pending.isNotEmpty) throw StateError('count');
      }
      final checked = <String>{};
      for (final e in p.items) {
        if (clean &&
            (await originalFor(owner, e.row, e.ref.kind))?.ref.encode() !=
                e.ref.encode()) {
          throw StateError('reference');
        }
        if (!checked.add(e.ref.encode())) continue;
        final bytes = await target.readOriginal(owner, e.ref, guard);
        if (!listEquals(bytes, await source(e.row, e.ref.kind))) {
          throw const FormatException();
        }
      }
      if (action == '预览清理影响') {
        plan = p;
        cleaning = true;
        status =
            '将移除本机 ${p.items.length} 条原件引用的源文件，仅留缩略图和 ${target.folder} 原件。离线、同步、导出与本机备份可能无法取得原件。同机目录不算异机备份。\n${[for (final (i, e) in p.items.indexed) "#${i + 1} ${e.ref.kind} ${e.ref.size} 字节"].join("\n")}';
        return;
      }
      if (!await guard()) return clear();
      await commitMove(
        owner,
        p.items,
        id,
        () => live(p, rows: false),
        clean: clean,
      );
      if (clean) {
        entries.clear();
        inventory.clear();
        retained.clear();
        await load();
      }
      status = clean
          ? '已清理本机来源，保留 NAS 原件'
          : '全部核验通过 · 已切换 ${p.items.length} 条引用 · 本机原件保留 · 异机待核验';
    } on NoSpace {
      status = '空间不足，来源和原引用保留';
    } catch (_) {
      status = '未切换或清理。请检查容量、权限、来源和目标内容，重新预览后续传。';
    } finally {
      if (active && !locked) changeMove(status, false);
    }
  }
}

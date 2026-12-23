import 'dart:convert';
import 'dart:typed_data';

class MediaRef {
  const MediaRef(
    this.id,
    this.location,
    this.size,
    this.hash,
    this.backup,
    this.colors, {
    this.preview,
  });
  final String id, location, hash;
  final int size;
  final bool backup;
  final Uint8List? colors, preview;
  bool get photo => colors != null;
}

typedef MediaGroup = ({bool similar, List<MediaRef> items});

bool _near(Uint8List a, Uint8List b) {
  var distance = 0;
  for (var i = 0; i < a.length; i++) {
    distance += (a[i] - b[i]).abs();
    if (distance > 12 * a.length) return false;
  }
  return true;
}

List<MediaGroup> mediaGroups(List<MediaRef> files) {
  final exact = <(bool, int, String), List<MediaRef>>{};
  final seen = <(bool, String)>{};
  for (final f in files) {
    if (!seen.add((f.photo, f.id))) continue;
    (exact[(f.photo, f.size, f.hash)] ??= []).add(f);
  }
  final candidates = <List<MediaRef>>[];
  for (final refs in exact.values) {
    final f = refs.first;
    if (!f.photo) continue;
    // Compare every candidate with the group anchor, never chain distant images.
    final match = candidates
        .where((g) => _near(g.first.colors!, f.colors!))
        .firstOrNull;
    if (match == null) {
      candidates.add([f]);
    } else {
      match.add(f);
    }
  }
  return [
    for (final refs in exact.values)
      if (refs.length > 1) (similar: false, items: refs),
    for (final photos in candidates)
      if (photos.length > 1) (similar: true, items: photos),
  ];
}

class ArchiveFile {
  ArchiveFile(this.refs, this.last);
  final List<MediaRef> refs;
  final DateTime? last;
  String get type => refs.first.photo ? '照片' : '视频';
  int get size => refs.first.size;
  bool idle(DateTime now) => last != null && now.difference(last!).inDays >= 90;
}

String usageKey(String id, bool photo, String hash) =>
    jsonEncode([id, photo, hash]);

List<ArchiveFile> archiveFiles(
  List<MediaRef> files,
  Map<String, DateTime> history,
  DateTime now,
) {
  final groups = <(bool, int, String), Map<String, MediaRef>>{};
  for (final f in files) {
    (groups[(f.photo, f.size, f.hash)] ??= {})[f.id] = f;
  }
  return groups.values.map((items) {
    DateTime? latest;
    for (final f in items.values) {
      final date = history[usageKey(f.id, f.photo, f.hash)];
      if (date == null || date.isAfter(now)) {
        return ArchiveFile(items.values.toList(), null);
      }
      if (latest == null || date.isAfter(latest)) latest = date;
    }
    return ArchiveFile(items.values.toList(), latest);
  }).toList()..sort((a, b) => b.size.compareTo(a.size));
}

part of 'diary_store.dart';

typedef StoryPlan = ({
  String stamp,
  String summary,
  int count,
  List<String> names,
});

bool ownsStory(
  Map<String, dynamic> r,
  String owner,
  String? family,
  String? self,
) {
  final tags = r['journalPeople'];
  if (tags != null && tags is! Map) return false;
  final subjects = {
    if (r.containsKey('memberKey')) r['memberKey'],
    if (tags is Map) ...tags.keys,
  };
  // Only the authenticated member can speak for themselves. Tags convey no grants.
  return r['kind'] == '时光日记' &&
      r['author'] == owner &&
      r['journalFamily'] == family &&
      subjects.every(
        (key) =>
            family != null && self != null && key == 'member:$family:$self',
      ) &&
      !r.containsKey('trashedAt') &&
      !r.containsKey('expiresAt') &&
      !r.containsKey('revoked') &&
      !r.containsKey('permissions') &&
      !r.containsKey('exportAllowed') &&
      r['viewOnly'] != true;
}

Future<StoryPlan> exportStories(
  String owner,
  String? family,
  String? self,
  Set<String> selection,
  Future<bool> Function() verify,
  bool Function() active, {
  StoryPlan? confirm,
}) async {
  final ids = selection.toList()..sort();
  var saved = false;
  try {
    final result = await _queued(owner, (db) async {
      if (!active() || !await verify() || !active()) {
        throw StateError('scope');
      }
      Future<StoryPlan> scan(Set<String>? approved) async {
        Future<void> send(String name, Uint8List bytes, bool append) async {
          if (!active() || !approved!.contains(name)) throw StateError('scope');
          await clipChannel.invokeMethod('writeStory', {
            'name': name,
            'bytes': bytes,
            'append': append,
          });
        }

        final files = <String>[], missing = <String>[], versions = <String>[];
        int count = 0;
        void check() {
          if (!active()) throw StateError('cancelled');
        }

        Future<void> add(String name, List<int> bytes) async {
          check();
          files.add(name);
          if (approved != null) {
            await send(
              name,
              bytes is Uint8List ? bytes : Uint8List.fromList(bytes),
              false,
            );
          }
        }

        for (final id in ids) {
          check();
          final result = await db
              .customSelect(
                'SELECT payload FROM diary WHERE id=? AND author=?',
                variables: [
                  Variable.withString(id),
                  Variable.withString(owner),
                ],
              )
              .getSingleOrNull();
          if (result == null) continue;
          final raw = result.read<String>('payload');
          final r = jsonDecode(raw) as Map<String, dynamic>;
          if (!ownsStory(r, owner, family, self)) continue;
          versions.add('$id/${sha256.convert(utf8.encode(raw))}');
          final name = 'story-${(++count).toString().padLeft(3, "0")}';
          await add('$name.txt', utf8.encode(r['body'] as String));
          if (r['privateAttachment'] == true) continue;
          if (r['photoHash'] != null || r['photo'] != null) {
            final data = r['photo'];
            Uint8List? bytes;
            if (data is String &&
                (r['photoHash'] == null ||
                    sha256.convert(utf8.encode(data)).toString() ==
                        r['photoHash'])) {
              try {
                bytes = base64Decode(data);
                (await decodePhoto(
                  bytes,
                  preview: true,
                  legacy: true,
                )).dispose();
              } catch (_) {
                bytes = null;
              }
            }
            if (bytes == null ||
                bytes.length < 8 ||
                !(bytes.first == 137 || bytes.first == 255)) {
              missing.add('$name 照片');
            } else {
              await add('$name.${bytes.first == 137 ? "png" : "jpg"}', bytes);
            }
          }
          if (r['video'] != null || r['videoBytes'] != null) {
            int size = 0;
            String? videoName;
            Stream<Uint8List> chunks() async* {
              for (int i = 0; size <= clipLimit; i++) {
                check();
                final part = await db
                    .customSelect(
                      'SELECT bytes FROM journal_clip WHERE story=? AND part=?',
                      variables: [Variable.withString(id), Variable.withInt(i)],
                    )
                    .getSingleOrNull();
                if (part == null) break;
                final chunk = part.read<Uint8List>('bytes');
                if (chunk.isEmpty) break;
                if (i == 0 && chunk.length >= 12) {
                  videoName =
                      '$name.${String.fromCharCodes(chunk, 8, 12) == "qt  " ? "mov" : "mp4"}';
                }
                size += chunk.length;
                if (approved != null && approved.contains(videoName)) {
                  await send(videoName!, chunk, i != 0);
                }
                yield chunk;
              }
            }

            final hash = await sha256.bind(chunks()).single;
            if (videoName == null ||
                size > clipLimit ||
                size != r['videoBytes'] ||
                hash.toString() != r['video']) {
              missing.add('$name 视频');
            } else {
              files.add(videoName!);
            }
          }
        }
        final summary = [
          '$count 篇 · ${files.length} 个文件',
          '无权或不可用 ${ids.length - count} 篇',
          '缺件 ${missing.length} 件',
          ...missing,
          ...files,
        ].join('\n');
        final stamp = sha256
            .convert(
              utf8.encode(
                jsonEncode([owner, family, self, ids, versions, summary]),
              ),
            )
            .toString();
        return (stamp: stamp, summary: summary, count: count, names: files);
      }

      final plan = await scan(null);
      if (confirm != null) {
        if (plan.count == 0 ||
            plan.stamp != confirm.stamp ||
            !await verify() ||
            !active()) {
          throw StateError('stale');
        }
        final written = await scan(plan.names.toSet());
        if (written.stamp != plan.stamp || !active()) throw StateError('stale');
      }
      return plan;
    });
    if (!active()) throw StateError('cancelled');
    saved = true;
    return result;
  } finally {
    if (confirm != null) await clipChannel.invokeMethod('finishStories', saved);
  }
}

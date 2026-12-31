import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';

Future<Directory?>? _root;
Future<Directory?> get sceneRoot => _root ??= _prepare().then((value) {
  if (value == null) _root = null;
  return value;
});
Future<Directory?> _prepare() async {
  try {
    final path = await const MethodChannel('yangyang/epoch')
        .invokeMethod<String>('diaryDirectory');
    if (path == null || path.isEmpty) return null;
    final root = Directory('$path/scene-v1');
    await SceneStore.recover(root);
    return root;
  } catch (_) {
    return null;
  }
}

typedef PracticeItem = ({String id, String label, bool recorded});

class SceneStore {
  SceneStore(Directory root, String owner, String child)
    : folder = Directory(
        '${root.path}/${sha256.convert(utf8.encode(jsonEncode([owner, child])))}',
      );
  final Directory folder;
  static Future<void> recover(Directory root) async {
    if (!await root.exists()) return;
    await for (final scope in root.list(followLinks: false)) {
      if (scope is! Directory ||
          !RegExp(r'^[0-9a-f]{64}$')
              .hasMatch(scope.uri.pathSegments.reversed.elementAt(1))) {
        continue;
      }
      await for (final entry in scope.list(followLinks: false)) {
        if (entry is Directory &&
            entry.path.startsWith('${scope.path}/draft-')) {
          await entry.delete(recursive: true);
        }
      }
    }
  }

  Future<File> draft() async {
    await folder.create(recursive: true);
    final dir = await folder.createTemp('draft-');
    return File('${dir.path}/voice.m4a');
  }

  Future<void> save(String label, File? voice) async {
    final dir = (voice ?? await draft()).parent;
    if (!dir.path.startsWith('${folder.path}/draft-') ||
        dir.parent.path != folder.path) {
      throw StateError('scope');
    }
    try {
      if (voice != null && await voice.length() == 0) {
        throw const FormatException();
      }
      await File('${dir.path}/progress').writeAsString(label, flush: true);
      await dir.rename(
        '${folder.path}/${DateTime.now().microsecondsSinceEpoch}-${const Uuid().v4()}',
      );
    } catch (_) {
      if (voice == null) await dir.delete(recursive: true);
      rethrow;
    }
  }

  static final valid = RegExp(r'^[0-9]+-[0-9a-f-]{36}$');
  File audio(String id) {
    if (!valid.hasMatch(id)) throw const FormatException();
    return File('${folder.path}/$id/voice.m4a');
  }

  Future<void> removeAudio(String id) async {
    await audio(id).delete();
  }

  Future<List<PracticeItem>> history() async {
    final items = <PracticeItem>[];
    if (await folder.exists()) {
      await for (final dir in folder.list(followLinks: false)) {
        if (dir is! Directory) continue;
        final id = dir.path.split('/').last;
        if (valid.hasMatch(id)) {
          items.add((
            id: id,
            label: await File('${dir.path}/progress').readAsString(),
            recorded: await audio(id).exists(),
          ));
        }
      }
    }
    return items..sort((a, b) => b.id.compareTo(a.id));
  }
}

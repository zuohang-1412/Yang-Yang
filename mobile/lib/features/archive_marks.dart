import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:uuid/uuid.dart';

import 'anniversary.dart';
import 'identity/data/identity_repository.dart';
import '../api/client.g.dart';

const _storage = FlutterSecureStorage(
  iOptions: IOSOptions(
    accessibility: KeychainAccessibility.unlocked_this_device,
  ),
);

// No row ID, payload or grant leaves the device. A user may explicitly sync
// an account-scoped pseudonym to suppress the same row after restoration.
String archiveKey(String owner, String id) =>
    const Uuid().v5(Namespace.url.value, 'yangyang/personal/$owner/$id');

class ArchiveMarks {
  ArchiveMarks(this.owner);
  final String owner;
  Set<String> local = {}, remote = {};
  String key(String row) => archiveKey(owner, row);
  bool contains(String row) =>
      (local.isNotEmpty && local.contains(key(row))) ||
      (remote.isNotEmpty && remote.contains(key(row)));
  String _slot(String scope) => 'archive.v1.$owner.$scope';
  Future<Set<String>> _read(String scope) async => Set<String>.from(
    jsonDecode(await _storage.read(key: _slot(scope)) ?? '[]'),
  );
  Future<void> load() async {
    local = await _read('local');
    remote = await _read('remote');
  }

  Future<void> setLocal(String row, bool value) async {
    final next = await _read('local');
    if (value) {
      next.add(key(row));
    } else {
      next.remove(key(row));
    }
    await _storage.write(key: _slot('local'), value: jsonEncode(next.toList()));
    local = next;
  }

  static Future<void> _tail = Future.value();
  Future<void> sync(IdentityRepository repo, {String? row, bool value = true}) {
    final result = _tail.then((_) => _sync(repo, row: row, value: value));
    _tail = result.catchError((Object _) {});
    return result;
  }

  Future<void> _sync(
    IdentityRepository repo, {
    String? row,
    bool value = true,
  }) async {
    final state = await checkArchive(repo, owner);
    if (!state.trusted) throw StateError('trust');
    final next = {
      for (final m in state.items)
        if (m.archived) m.story,
    };
    if (row != null) {
      final token = key(row);
      final version =
          state.items.where((m) => m.story == token).firstOrNull?.version ?? 0;
      final result = await repo.authenticated(
        (api, t) => api.markPersonal(
          ArchiveChange(
            story: token,
            owner: owner,
            version: version,
            archived: value,
          ),
          t,
        ),
      );
      if (result.story != token || result.archived != value) {
        throw StateError('changed');
      }
      if (value) {
        next.add(token);
      } else {
        next.remove(token);
      }
    }
    if (await repo.diaryOwner() != owner) throw StateError('session');
    final stored = await _read('remote');
    if (stored.length != next.length || !stored.containsAll(next)) {
      await _storage.write(
        key: _slot('remote'),
        value: jsonEncode(next.toList()),
      );
    }
    remote = next;
  }
}

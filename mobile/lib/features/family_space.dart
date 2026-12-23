import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

import '../api/transport.dart';

String attachmentPath(
  String root,
  String owner,
  String family,
  String member,
) =>
    '$root/attachments/${sha256.convert(utf8.encode(jsonEncode([Transport.origin, owner, family, member])))}';

Future<Directory> openAttachments(
  String owner,
  String family,
  String member,
) async {
  final root = await const MethodChannel('yangyang/epoch')
      .invokeMethod<String>('diaryDirectory');
  if (root == null || root.isEmpty) throw StateError('directory');
  return Directory(attachmentPath(root, owner, family, member))
      .create(recursive: true);
}

bool canTagInFamily(Map<String, dynamic> row, String family) =>
    row['kind'] == '时光日记' &&
    inFamily({...row, 'journalFamily': row['journalFamily'] ?? family}, family);

bool inFamily(Map<String, dynamic> row, String? family) {
  if (family == null) return true;
  if (row['kind'] == '时光日记' && row['journalFamily'] != family) return false;
  final key = row['memberKey'];
  if (key != null && !key.toString().startsWith('member:$family:')) {
    return false;
  }
  return (row['recipients'] as List?)?.every((p) => p['family'] == family) ??
      true;
}

// A fresh ticket also invalidates an earlier visit to the same family.
class FamilyVisits {
  int _generation = 0;
  int get ticket => _generation;
  int advance() => ++_generation;
  bool accepts(int value) => value == _generation;
}

// Sharing a personal story must not retag or relocate the original. Existing
// household tags, explicit recipients and member restrictions still apply.
bool canShareIn(Map<String, dynamic> row, String family) =>
    row['kind'] == '时光日记' ? canTagInFamily(row, family) : inFamily(row, family);

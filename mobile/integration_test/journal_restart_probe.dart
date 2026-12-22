import 'package:yangyang/features/diary.dart';
// Android debug fixture. Install once and launch twice without an API.
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/family_space.dart';
import 'package:yangyang/features/offline_record.dart';
import 'package:yangyang/features/visibility.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  const fixture =
      'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAUklEQVR4nO3PMQ0AAAgDMLQgDv8OhgQuviY10Mr0q568KgEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQGBywK9kHFpfO54dgAAAABJRU5ErkJggg==';
  const author = 'fictional-112-offline';
  const recipient = Audience('family-A', 1, 'fictional-B', '小禾');
  const occurred = '2020-05-20T08:30:00.000';
  const tags = {'member:family-A:kid1': '苗苗', 'member:family-A:kid2': '苗苗'};
  final bin = (await diaryRows(
    author,
    includeTrash: true,
  )).where((e) => e['trashedAt'] != null);
  if (bin.isNotEmpty) {
    final saved = bin.single;
    if (saved['photo'] != fixture ||
        (await pendingLife(author)).single != saved['id']) {
      throw StateError('trash restart');
    }
    await restoreDiary(author, saved, () async => true);
    if ((await diaryRows(author)).first['photo'] != fixture) {
      throw StateError('restore');
    }
    await pendingLife(author, complete: saved['id']);
  }
  final before = await diaryRows(author);
  if (before.isEmpty) {
    await diaryRows(
      author,
      append: {'author': author, 'body': '虚构旧日常', 'time': '2020-05-20'},
    );
    await diaryRows(
      author,
      append: {
        ...offlineFields('时光日记', '', fixture),
        'author': author,
        'body': '虚构回忆',
        'occurredAt': occurred,
        'time': DateTime.now().toIso8601String(),
        'journalFamily': 'family-A',
        'recipients': [recipient.json],
      },
    );
    final first = (await diaryRows(author)).first;
    await markTextPending(author, first, true, approval: 'mock');
    final sending = (await diaryRows(author)).first;
    await pendingLife(author, begin: first['id']);
    await setJournalPeople(author, first, 'family-A', tags, () => true);
    final tagged = (await diaryRows(author)).first;
    if (tagged['approval'] != 'mock' ||
        tagged['textPending'] != true ||
        sharedText(tagged) != sharedText(first) ||
        tagged['version'] != first['version']) {
      throw StateError('pending');
    }
    await expectRejected(author, first, () => true);
    await expectRejected(author, tagged, () => false);
    await markTextPending(author, sending, false);
    await setJournalPeople(author, tagged, 'family-A', tags, () => true);
  }
  final rows = await diaryRows(author);
  final journal = rows.first;
  if (journal['peopleRevision'] != 2 ||
      (journal['version'] ?? 0) != (before.isEmpty ? 0 : 2) ||
      journal['approval'] != null ||
      (await pendingLife(author)).isNotEmpty ||
      tags.keys.any(
        (k) =>
            onDay(inMonth(rows, DateTime.utc(2020, 5)), null, k).single['id'] !=
            journal['id'],
      ) ||
      journal['photo'] != fixture ||
      rows.length != 2 ||
      rows.last['body'] != '虚构旧日常' ||
      journal['body'] != '虚构回忆' ||
      journal['author'] != author ||
      journal['occurredAt'] != occurred ||
      scopeLabel(journal).contains('小禾') != before.isEmpty ||
      !inFamily(journal, null) ||
      !inFamily(journal, 'family-A') ||
      inFamily(journal, 'family-B') ||
      allowed({recipient}, {}, 'family-A') ||
      journal['textPending'] == true ||
      (await diaryRows('fictional-B')).isNotEmpty) {
    throw StateError('journal restart');
  }
  if (before.isNotEmpty) {
    final copy = Map<String, dynamic>.of(journal)
      ..remove('id')
      ..remove('version')
      ..['recipients'] = [recipient.json];
    final sent = (await diaryRows(author, append: copy)).first;
    final id = sent['id'] as String;
    await pendingLife(author, begin: id);
    await setJournalPeople(author, sent, 'family-A', {}, () => true);
    final updated = (await diaryRows(author)).first;
    if (updated['textPending'] == true ||
        sharedText(updated) != sharedText(sent)) {
      throw StateError('resend');
    }
    await diaryRows(
      author,
      trash: true,
      edit: (id: id, version: 0, text: '', active: () => true),
    );
    await expectRejected(author, updated, () => true);
    if ((await pendingLife(author)).single != id) {
      throw StateError('withdrawal');
    }
    await pendingLife(author, complete: id);
    if ((await pendingLife(author)).isNotEmpty ||
        (await diaryRows(author)).length != 2) {
      throw StateError('withdrawal receipt');
    }
  }
  if (before.isEmpty) {
    await diaryRows(
      author,
      trash: true,
      edit: (
        id: journal['id'] as String,
        version: 0,
        text: '',
        active: () => true,
      ),
    );
  }
  debugPrint(
    'journal112 verified before=${before.length} after=${rows.length}',
  );
  runApp(const SizedBox());
}

Future<void> expectRejected(
  String author,
  Map<String, dynamic> row,
  bool Function() active,
) async {
  try {
    await setJournalPeople(author, row, 'family-A', {}, active);
  } on StateError {
    return;
  }
  throw StateError('stale mutation');
}

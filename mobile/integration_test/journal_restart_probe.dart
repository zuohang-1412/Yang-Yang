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
  const author = 'fictional-108-restart';
  const recipient = Audience('family-A', 1, 'fictional-B', '小禾');
  const occurred = '2020-05-20T08:30:00.000';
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
  }
  final rows = await diaryRows(author);
  final journal = rows.first;
  if (journal['photo'] != fixture ||
      rows.length != 2 ||
      rows.last['body'] != '虚构旧日常' ||
      journal['body'] != '虚构回忆' ||
      journal['author'] != author ||
      journal['occurredAt'] != occurred ||
      !scopeLabel(journal).contains('小禾') ||
      !inFamily(journal, null) ||
      !inFamily(journal, 'family-A') ||
      inFamily(journal, 'family-B') ||
      allowed({recipient}, {}, 'family-A') ||
      journal['textPending'] == true ||
      (await diaryRows('fictional-B')).isNotEmpty) {
    throw StateError('journal restart');
  }
  debugPrint(
    'journal108 verified before=${before.length} after=${rows.length}',
  );
  runApp(const SizedBox());
}

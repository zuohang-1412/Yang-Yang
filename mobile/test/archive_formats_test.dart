import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/archive_formats.dart';
import 'package:yangyang/features/diary_store.dart';

void main() {
  test('只接受来源明确的本人作品，不从标签、持有文件或下载推断授权', () {
    const row = {
      'author': 'a',
      'kind': '时光日记',
      'subject': '自己',
      'body': '虚构手记',
    };
    expect(personalSource(row, 'a'), isTrue);
    expect(personalSource(row, 'b'), isFalse);
    for (final field in <Map<String, dynamic>>[
      {'subject': '同名'},
      {
        'journalPeople': {'member:home1:k': '同名', 'member:home2:k': '同名'},
      },
      {'memberKey': 'member:home1:k'},
      {'recipients': []},
      {'trashedAt': '昨天'},
      {'hidden': true},
      {'revoked': true},
      {'exportAllowed': false},
      {'viewOnly': true},
      {
        'permissions': ['download', 'transfer'],
      },
      {'photoOwner': '他人'},
      {
        'attachment': {'owner': '他人'},
      },
      {'journalFamily': 'home'},
    ]) {
      expect(
        personalSource({...row, 'photo': '虚构原件', ...field}, 'a'),
        isFalse,
        reason: field.toString(),
      );
    }
  });
  test('每种格式只计可用类型', () {
    for (final f in ArchiveFormat.values) {
      expect(ArchiveKind.values.where(f.accepts), switch (f) {
        ArchiveFormat.originals => [ArchiveKind.photo, ArchiveKind.video],
        ArchiveFormat.diary => [ArchiveKind.diary],
        ArchiveFormat.pdf => [
          ArchiveKind.diary,
          ArchiveKind.photo,
          ArchiveKind.gift,
        ],
        ArchiveFormat.data => ArchiveKind.values,
      });
    }
  });
}

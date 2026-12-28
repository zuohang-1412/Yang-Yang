import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/account_storage.dart';
import 'package:yangyang/features/anniversary.dart';
import 'package:yangyang/features/reminders.dart';

import 'anniversary_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('升级时合并自定义日期与个人归档，已删除的旧日期不会复活', () async {
    final prefix = 'anniversary.${sha256.convert(utf8.encode("A"))}';
    await seedAnniversaries({
      '$prefix.领证': '2015-01-01',
      '$prefix.dates.v2': jsonEncode([
        const SpecialDay('相识', '相遇那天', '2019-01-01', 3),
        const SpecialDay('custom', '毕业日', '2016-01-01', 1),
      ]),
    });
    expect(await anniversary('A', '领证'), isNull);
    await saveDateField('A', 'relation.相识', 'old');
    await reconcileDates('A', {'old'});
    expect((await memories('A')).values.single['title'], '相遇那天');
    expect((await specialDays('A')).single.id, 'custom');
    expect(await dueAnniversaries('A', DateTime(2026, 12, 31)), {
      'anniversary:custom:2027-01-01',
    });
    await reconcileDates('A', {'old', 'another'});
    expect((await memories('A')).length, 1);
    expect((await specialDays('A')).single.title, '毕业日');
    expect(await asOtherAccount(() => specialDays('B')), isEmpty);
  });
  test('空列表覆盖旧版日期，写入归档后仍为空', () async {
    final prefix = 'anniversary.${sha256.convert(utf8.encode("A"))}';
    await seedAnniversaries({
      '$prefix.相识': '2012-12-12',
      '$prefix.dates.v2': '[]',
    });
    await reconcileDates('A', {'old'});
    expect(await memories('A'), isEmpty);
    expect(await specialDays('A'), isEmpty);
  });
  test('分别处理不同家的解除事件，保留待核对的新日期', () async {
    await seedAnniversaries({});
    await saveDateField('A', '相识', '2012-02-01');
    await saveDateField('A', 'relation.相识', 'pair2');
    await saveDateField('A', 'pending.相识', '2025-04-01');
    await reconcileDates('A', {'pair1'});
    expect(await anniversary('A', '相识'), '2012-02-01');
    await reconcileDates('A', {'pair1', 'pair2'});
    expect(await anniversary('A', '相识'), isNull);
    expect((await memories('A')).keys.single, 'pair2.相识');
    final raw = serverRecordsEnabled
        ? (await accountStorage.authenticatedOwner(
            'A',
            (api, token) => api.privateAnniversaries(token),
          )).payload
        : (await const FlutterSecureStorage().readAll()).values.single;
    expect(jsonDecode(raw)['pending.相识'], '2025-04-01');
  });
  test('跨年提醒期解除，旧数据只转一次，隐藏删除不影响另一账号', () async {
    final prefix = 'anniversary.${sha256.convert(utf8.encode("A"))}';
    await seedAnniversaries({
      '$prefix.相识': '2020-01-01',
      '$prefix.lead.相识': '3',
    });
    final now = DateTime(2026, 12, 30);
    expect(await dueAnniversaries('A', now), isNotEmpty);
    final calls = <String>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(alerts, (call) async {
      calls.add(call.method);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(alerts, null));
    final seen = <String>{};
    final fresh = await dueAnniversaries('A', now);
    final rule = ReminderRule()..enabled = true;
    expect(rule.allows(360), isFalse);
    expect(rule.allows(420), isTrue);
    expect(
      await deliverReminder(
        seen: seen,
        fresh: fresh,
        save: () async => true,
        verify: () async {
          await reconcileDates('A', {'old'});
          return (await dueAnniversaries('A', now)).containsAll(fresh);
        },
        allowed: () => rule.allows(420),
        show: () async {
          calls.add('show');
          return true;
        },
      ),
      isFalse,
    );
    expect(calls, ['clearDate']);
    expect(seen, isEmpty);
    expect(await dueAnniversaries('A', now), isEmpty);
    expect(await anniversary('A', '相识'), isNull);
    expect((await asOtherAccount(() => memories('B'))), isEmpty);
    final key = (await memories('A')).keys.single;
    await editMemory('A', key, true);
    expect((await memories('A'))[key]['hidden'], true);
    await saveDateField('A', '相识', '2023-01-01');
    await reconcileDates('A', {'old'});
    expect(await anniversary('A', '相识'), '2023-01-01');
    await editMemory('A', key, null);
    await reconcileDates('A', {'old'});
    expect(await memories('A'), isEmpty);
    await reconcileDates('A', {'old', 'new'});
    expect((await memories('A')).values.single['date'], '2023-01-01');
  });
}

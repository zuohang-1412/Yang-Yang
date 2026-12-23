import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/assistant_draft.dart';

void main() {
  final now = DateTime(2026, 12, 31, 9);
  test('补充中文时间只调整已有草稿，保留跨年日期和事项', () {
    final initial = personalDraft('明天 11:00 去公园', now);
    expect(initial, (
      title: '去公园',
      date: DateTime(2027, 1, 1, 11),
      exact: true,
    ));
    expect(personalDraft('改到下午三点半', now, initial), (
      title: '去公园',
      date: DateTime(2027, 1, 1, 15, 30),
      exact: true,
    ));
    expect(personalDraft('改到后天', now, initial), (
      title: '去公园',
      date: DateTime(2027, 1, 2, 11),
      exact: true,
    ));
    expect(personalDraft('改到下午三点半', now), isNull);
  });
  test('保留事项里的中文数字，拒绝无效日期与空白内容', () {
    expect(personalDraft('今晚七点接二宝', now), (
      title: '接二宝',
      date: DateTime(2026, 12, 31, 19),
      exact: true,
    ));
    expect(personalDraft('明天下午 3 点取快递', now), (
      title: '取快递',
      date: DateTime(2027, 1, 1, 15),
      exact: true,
    ));
    expect(personalDraft('2027-02-29 09:00 散步', now), isNull);
    expect(personalDraft('明天 26:15 散步', now), isNull);
    expect(personalDraft('明天 07:00', now), isNull);
    expect(personalDraft(' ', now), isNull);
    expect(personalDraft('买两袋面粉', now), (
      title: '买两袋面粉',
      date: null,
      exact: false,
    ));
  });
}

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

  test('模型提取待办，跨年、跨周和追问改期都用本机日历', () {
    final task = modelTask(
      '{"action":"create_todo","title":"买牛奶","date":"明天","time":"08:00","remind":true}',
      now,
    )!;
    expect(task.draft, (
      title: '买牛奶',
      date: DateTime(2027, 1, 1, 8),
      exact: true,
    ));
    expect(task.remind, isTrue);
    final moved = modelTask(
      '{"action":"update_todo","time":"09:30"}',
      now,
      task,
    )!;
    expect(moved.draft, (
      title: '买牛奶',
      date: DateTime(2027, 1, 1, 9, 30),
      exact: true,
    ));
    final next = modelTask(
      '{"action":"update_todo","date":"下周一","remind":false}',
      now,
      moved,
    )!;
    expect(next.draft.date, DateTime(2027, 1, 4, 9, 30));
    expect(next.remind, isFalse);
    expect(
      modelTask(
        '{"action":"create_todo","title":"取包裹","afterMinutes":45}',
        DateTime(2026, 12, 31, 23, 50),
      )!.draft.date,
      DateTime(2027, 1, 1, 0, 35),
    );
    expect(
      modelTask(
        '${'\u0060' * 3}json\n{"action":"create_todo","title":"吃饭"}\n${'\u0060' * 3}',
        now,
      )!.draft.date,
      isNull,
    );
  });

  test('普通回复不执行，拒绝缺失草稿、未知操作、无效日期与畸形输出', () {
    expect(modelTask('今天天气不错', now), isNull);
    expect(
      modelTask('我举一个例子 {"action":"create_todo","title":"示例"}', now),
      isNull,
    );
    for (final invalid in [
      '{"action":"update_todo","title":"不存在"}',
      '{"action":"create_todo","title":"  "}',
      '{"action":"create_todo","title":"示例","date":"2027-02-29"}',
      '{"action":"create_todo","title":"示例","time":"25:70"}',
      '{"action":"create_todo","title":"示例","remind":"false"}',
      '{"action":"create_todo","title":"示例","afterMinutes":-1}',
      '{"action":"create_todo","title":"示例","recipient":"其他人"}',
      '{"action":"delete_todo","id":"a"}',
      '{"action":"create_todo"',
    ]) {
      expect(
        () => modelTask(invalid, now),
        throwsFormatException,
        reason: invalid,
      );
    }
  });
}

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/app/design.dart';
import 'package:yangyang/features/diary.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

const _owner = 'YY0000000001';
const _body = '正文只在阅读时可见';

class _Board extends Transport {
  Completer<void>? delay;
  bool requested = false;
  bool received = false;
  String? receivedContent;
  List<LetterInfo> envelopes = const [];
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (path == '/v1/me/letters' && method == 'GET') {
      return LetterList(items: envelopes).toJson();
    }
    if (path == '/v1/photos/media') {
      return {'here': 'session', 'devices': [], 'items': []};
    }
    if (path != '/v1/life') throw const ApiFailure('network');
    requested = true;
    if (delay != null) await delay!.future;
    return {
      'items': [
        if (received)
          LifeItem(
            family: 'family',
            record: 'incoming',
            version: 1,
            content:
                receivedContent ??
                '日记 · ${minuteLabel(DateTime.now())} · 纸船\n家人的正文',
            incoming: true,
            peer: '小林',
          ).toJson(),
      ],
      'scopes': [
        {
          'account': _owner,
          'member': 'me',
          'family': 'family',
          'session': 'session',
          'device': 'ios',
          'name': '一家人',
          'enabled': true,
          'revision': 1,
          'generation': 0,
        },
      ],
    };
  }
}

class _Account extends IdentityRepository {
  final String id;
  _Account(this.api, [this.id = _owner])
    : super(api, const FlutterSecureStorage());
  final ApiClient api;
  @override
  Future<T> authenticatedOwner<T>(
    String owner,
    Future<T> Function(ApiClient, String) request,
  ) => authenticated(request);
  @override
  Future<String?> diaryOwner() async => id;
  @override
  Future<T> authenticated<T>(Future<T> Function(ApiClient, String) request) =>
      request(api, 'session');
}

Future<void> _start(
  WidgetTester t,
  _Board board, {
  String? title,
  bool shared = false,
  bool stopped = false,
  bool history = false,
  bool mixed = false,
  bool tasks = false,
}) async {
  FlutterSecureStorage.setMockInitialValues({});
  final dir = createLocalRecordFixture();
  const channel = MethodChannel('yangyang/epoch');
  final messenger = t.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (_) async => dir.path);
  addTearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    dir.deleteSync(recursive: true);
  });
  if (tasks) {
    for (final state in ['sent', 'draft:小林', 'retry:小林']) {
      final task = (await todoRows(
        _owner,
        append: '任务$state',
        verify: () async => true,
      )).first;
      await todoState(_owner, task.id, state, () async => true);
    }
  }
  if (!board.received) {
    final now = DateTime.now();
    if (mixed) {
      for (final data in [
        {
          'kind': '购物清单',
          'body': '周末采购',
          'shopping': {'鲜花': false},
        },
        {'kind': '账目', 'body': '午餐', 'cents': 3680},
        {'kind': '健康', 'body': '晨起', 'temperature': 36.5},
      ]) {
        await diaryRows(
          _owner,
          append: {
            'author': _owner,
            'subject': '自己',
            'time': now.toIso8601String(),
            ...data,
          },
        );
      }
    }
    if (history) {
      final yesterday = DateTime(now.year, now.month, now.day - 1, 10);
      for (final date in [false, true]) {
        await diaryRows(
          _owner,
          append: {
            'author': _owner,
            'subject': '自己',
            'kind': '日记',
            'title': '昨日散步',
            'body': date ? '河畔约会' : '散步',
            'time': yesterday.toIso8601String(),
            'date': date,
          },
        );
      }
    }
    await diaryRows(
      _owner,
      append: {
        'kind': '日记',
        'author': _owner,
        'subject': '自己',
        'body': _body,
        'time': DateTime(
          now.year,
          now.month,
          now.day,
          15,
          19,
        ).toIso8601String(),
        'title': ?title,
        if (stopped) 'textSharingStopped': true,
        if (shared) ...{
          'textSharedVersion': 0,
          'recipients': [
            {
              'name': '小林',
              'id': 'YY0000000002',
              'family': 'family',
              'version': 1,
            },
          ],
        },
      },
    );
  }
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        identityProvider.overrideWithValue(_Account(ApiClient(board))),
        letterRepository.overrideWithValue(_Account(ApiClient(board))),
      ],
      child: MaterialApp(
        theme: yangTheme(),
        home: ForegroundHost(
          unlocked: () => true,
          child: const Diary(embedded: true, initialView: DiaryView.history),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
}

Future<void> _hit(WidgetTester t, Finder target) async {
  await t.ensureVisible(target);
  await t.pumpAndSettle();
  await t.tap(target);
  await t.pumpAndSettle();
}

class _CareBoard extends _Board {
  bool enabled = true;
  bool second = true;
  bool mine = false;
  final changes = <String, Map<String, dynamic>>{};
  final mutations = <Map<String, dynamic>>[];
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (path == '/v1/families') return {'items': []};
    if (path == '/v1/elder-families') {
      return {
        'items': [
          {
            'familyId': 'home',
            'familyName': '小家',
            'ties': [
              for (final child in ['豆豆', '芽芽', '果果'])
                {
                  'childName': child,
                  'relationId': 'tie-$child',
                  'role': 'maternal_grandmother',
                  'inviterNickname': '小禾',
                  'invitationTail': '123456',
                },
            ],
          },
        ],
      };
    }
    if (!path.startsWith('/v1/basic-care')) {
      return super.send(method, path, body: body, token: token);
    }
    final child = (body!['ref'] as String).substring(4);
    final allowed = child == '芽芽' && second || (child == '豆豆' && enabled);
    if (path.endsWith('/entries')) {
      mutations.add(body);
      if (body['action'] != 'add') changes[body['recordId']] = body;
    }
    final now = DateTime.now();
    return {
      'enabled': allowed,
      'child': child,
      'revision': allowed ? 0 : 1,
      'links': [],
      'items': [
        if (allowed)
          for (final offset in [0, 1])
            if (changes['$child-$offset']?['action'] != 'delete')
              {
                'id': '$child-$offset',
                'category': 'bowel',
                'note': changes['$child-$offset']?['note'] ?? '第$offset次',
                'author': '阿远',
                'mine': mine,
                'version': changes.containsKey('$child-$offset') ? '2' : '1',
                'quantity': 0.0,
                'unit': '',
                'occurred':
                    changes['$child-$offset']?['occurred'] ??
                    DateTime(
                      now.year,
                      now.month,
                      now.day - offset,
                      16,
                      30,
                    ).toUtc().toIso8601String(),
              },
      ],
    };
  }
}

void main() {
  group('照护时光', () {
    Finder key(String name) => find.byKey(ValueKey(name));
    testWidgets('照护和日记按发生时间混排，孩子、日期联合筛选，分享列表不混入照护', (t) async {
      await _start(t, _CareBoard(), title: '水彩画');
      final first = find.textContaining('豆豆 · 排便');
      expect(first, findsOneWidget);
      expect(t.getCenter(first).dy, lessThan(t.getCenter(find.text('水彩画')).dy));
      expect(find.textContaining('果果'), findsNothing);
      await _hit(t, key('filter-sharing'));
      await _hit(t, key('sharing-sent'));
      expect(first, findsNothing);
      await _hit(t, key('filter-category'));
      await _hit(t, key('moment-care'));
      expect(find.text('水彩画'), findsNothing);
      expect(first, findsOneWidget);
      await _hit(t, find.byTooltip('按孩子'));
      expect(find.text('果果'), findsNothing);
      await _hit(t, find.text('芽芽'));
      await _hit(t, key('filter-date'));
      await _hit(t, key('date-yesterday'));
      expect(first, findsNothing);
      expect(find.textContaining('第1次'), findsOneWidget);
      expect(find.textContaining('第0次'), findsNothing);
      await _hit(t, find.textContaining('芽芽 · 排便'));
      expect(find.textContaining('阿远'), findsWidgets);
      expect(find.text('照护详情'), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.textContaining('已开启照护的长辈'), findsOneWidget);
      for (final label in ['修改记录', '删除记录', '管理分享']) {
        expect(find.text(label), findsNothing);
      }
      await t.pumpWidget(const SizedBox());
    });
    Future<void> chooseChild(WidgetTester t, String name) async {
      await _hit(t, find.text('照护孩子'));
      expect(find.text('选择孩子'), findsOneWidget);
      expect(find.text('果果'), findsNothing);
      expect(find.text('全部孩子'), findsNothing);
      await _hit(t, find.text(name).last);
    }

    Future<void> pick(WidgetTester t, String field, DateTime when) async {
      await _hit(t, find.text(field));
      Navigator.of(t.element(find.text('确定').last))
          .pop(DateUtils.dateOnly(when));
      await t.pumpAndSettle();
      Navigator.of(t.element(find.text('确定').last))
          .pop(TimeOfDay.fromDateTime(when));
      await t.pumpAndSettle();
    }

    Future<_CareBoard> ownDetail(WidgetTester t) async {
      final board = _CareBoard()
        ..mine = true
        ..second = false;
      await _start(t, board);
      await _hit(t, key('filter-date'));
      await _hit(t, key('date-yesterday'));
      await _hit(t, find.textContaining('豆豆 · 排便'));
      expect(find.text('照护详情'), findsOneWidget);
      expect(find.text('第1次'), findsOneWidget);
      expect(find.text('管理分享'), findsNothing);
      return board;
    }

    testWidgets('本人从详情编辑，保存后详情和时光展示新内容及发生时间', (t) async {
      final board = await ownDetail(t);
      await _hit(t, find.text('修改记录'));
      expect(find.text('编辑记录'), findsOneWidget);
      expect(find.textContaining('豆豆 · 排便'), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('第1次'), findsOneWidget);
      await t.enterText(find.byType(TextField), ' ');
      await _hit(t, find.text('保存修改'));
      expect(find.text('请填写排便情况'), findsOneWidget);
      expect(board.mutations, isEmpty);
      final now = DateTime.now();
      final before = DateTime(now.year, now.month, now.day - 2, 8, 15);
      await pick(t, '发生时间', before);
      await t.enterText(find.byType(TextField), '早上一次');
      await _hit(t, find.text('保存修改'));
      final change = board.mutations.single;
      expect(change['recordId'], '豆豆-1');
      expect(change['version'], '1');
      expect(change['action'], 'edit');
      expect(change['occurred'], before.toUtc().toIso8601String());
      expect(find.text('照护详情'), findsOneWidget);
      expect(find.text('早上一次'), findsOneWidget);
      expect(find.textContaining(minuteLabel(before)), findsOneWidget);
      await t.pageBack();
      await t.pumpAndSettle();
      expect(find.textContaining('豆豆 · 排便 · 早上一次'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('离开编辑页时只提示实际修改，继续编辑保留内容，放弃回到原详情', (t) async {
      final board = await ownDetail(t);
      await _hit(t, find.text('修改记录'));
      await _hit(t, find.byTooltip('返回'));
      expect(find.text('照护详情'), findsOneWidget);
      await _hit(t, find.text('修改记录'));
      await t.enterText(find.byType(TextField), '未保存');
      await _hit(t, find.byTooltip('返回'));
      await _hit(t, find.text('继续编辑'));
      expect(find.text('未保存'), findsOneWidget);
      await _hit(t, find.byTooltip('返回'));
      await _hit(t, find.text('放弃修改'));
      expect(find.text('照护详情'), findsOneWidget);
      expect(find.text('第1次'), findsOneWidget);
      expect(board.mutations, isEmpty);
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('取消删除仍在照护详情，确认删除后返回时光', (t) async {
      final board = await ownDetail(t);
      await _hit(t, find.text('删除记录'));
      await _hit(t, find.text('取消'));
      expect(find.text('照护详情'), findsOneWidget);
      expect(board.mutations, isEmpty);
      await _hit(t, find.text('删除记录'));
      await _hit(t, find.text('确认删除'));
      expect(board.mutations.single['action'], 'delete');
      expect(find.text('照护详情'), findsNothing);
      expect(find.text('时光'), findsOneWidget);
      expect(find.textContaining('豆豆 · 排便'), findsNothing);
      await t.pumpWidget(const SizedBox());
    });

    for (final action in ['选择日期', '放弃修改', '确认删除']) {
      testWidgets('长辈在$action时被撤权，收起整个照护页面和弹窗', (t) async {
        final board = await ownDetail(t);
        if (action == '确认删除') {
          await _hit(t, find.text('删除记录'));
          expect(find.text('确认删除'), findsOneWidget);
        } else {
          await _hit(t, find.text('修改记录'));
          await t.enterText(find.byType(TextField), '未保存');
          if (action == '选择日期') {
            await _hit(t, find.text('发生时间'));
            expect(find.text('确定'), findsOneWidget);
          } else {
            await _hit(t, find.byTooltip('返回'));
            expect(find.text('放弃修改'), findsOneWidget);
          }
        }
        board.enabled = false;
        await t.pump(const Duration(seconds: 6));
        await t.pumpAndSettle();
        expect(find.text('时光'), findsOneWidget);
        expect(find.textContaining('豆豆'), findsNothing);
        expect(find.text('未保存'), findsNothing);
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.text('确定'), findsNothing);
        expect(board.mutations, isEmpty);
        await t.pumpWidget(const SizedBox());
      });
    }

    testWidgets('只有一个可照护孩子也可以查看选择列表，重新打开能选新加入的孩子', (t) async {
      final board = _CareBoard()..second = false;
      await _start(t, board);
      await _hit(t, find.byTooltip('新建记录'));
      await _hit(t, key('create-care'));
      expect(find.text('豆豆'), findsOneWidget);
      await chooseChild(t, '豆豆');
      await _hit(t, find.text('排便'));
      board.second = true;
      await chooseChild(t, '芽芽');
      await t.enterText(find.byType(TextField), '记录给芽芽');
      await _hit(t, find.text('保存'));
      expect(board.mutations.single['ref'], 'tie-芽芽');
      await t.pumpWidget(const SizedBox());
    });

    for (final kind in ['排便', '饮食']) {
      testWidgets('$kind 可以补记到昨天，在照护请求中提交所选本地时间', (t) async {
        final board = _CareBoard()..second = false;
        await _start(t, board);
        await _hit(t, find.byTooltip('新建记录'));
        await _hit(t, key('create-care'));
        await _hit(t, find.text(kind));
        final now = DateTime.now();
        final yesterday = DateTime(now.year, now.month, now.day - 1, 9, 23);
        await pick(t, '发生时间', yesterday);
        expect(find.text(minuteLabel(yesterday)), findsOneWidget);
        await t.enterText(
          find.byType(TextField).first,
          kind == '饮食' ? '90' : '上午一次',
        );
        await _hit(t, find.text('保存'));
        expect(
          board.mutations.single['occurred'],
          yesterday.toUtc().toIso8601String(),
        );
        await t.pumpWidget(const SizedBox());
      });
    }
    for (final timeOpen in [false, true]) {
      testWidgets('家长关闭权限时，连同未提交表单一起关闭${timeOpen ? '时间' : '日期'}选择器', (t) async {
        final board = _CareBoard()..second = false;
        await _start(t, board);
        await _hit(t, find.byTooltip('新建记录'));
        await _hit(t, key('create-care'));
        await _hit(t, find.text('排便'));
        await t.enterText(find.byType(TextField), '暂不保存');
        await _hit(t, find.text('发生时间'));
        if (timeOpen) await _hit(t, find.text('确定').last);
        expect(find.text('确定'), findsOneWidget);
        board.enabled = false;
        await t.pump(const Duration(seconds: 6));
        await t.pumpAndSettle();
        expect(find.text('确定'), findsNothing);
        expect(find.text('暂不保存'), findsNothing);
        expect(board.mutations, isEmpty);
        await t.pumpWidget(const SizedBox());
      });
    }
    testWidgets('跨夜睡眠按入睡时间记录，自动计算时长，醒来不能早于入睡', (t) async {
      final board = _CareBoard()..second = false;
      await _start(t, board);
      await _hit(t, find.byTooltip('新建记录'));
      await _hit(t, key('create-care'));
      await _hit(t, find.text('睡眠'));
      final now = DateTime.now();
      final start = DateTime(now.year, now.month, now.day - 2, 23, 55);
      final end = DateTime(now.year, now.month, now.day - 1, 0, 25);
      await pick(t, '入睡时间', start);
      await pick(t, '醒来时间', start.subtract(const Duration(minutes: 1)));
      await _hit(t, find.text('保存'));
      expect(board.mutations, isEmpty);
      expect(find.textContaining('醒来时间应晚于入睡时间'), findsOneWidget);
      await pick(t, '醒来时间', end);
      expect(find.text('30'), findsOneWidget);
      await _hit(t, find.text('保存'));
      final saved = board.mutations.single;
      expect(saved['quantity'], 30);
      expect(saved['occurred'], start.toUtc().toIso8601String());
      await t.pumpWidget(const SizedBox());
    });
    testWidgets('新建照护只列可用孩子，错误数量不发送，饮食由服务端署名', (t) async {
      final board = _CareBoard();
      await _start(t, board);
      await _hit(t, find.byTooltip('新建记录'));
      await _hit(t, key('create-care'));
      expect(find.text('新建记录'), findsOneWidget);
      expect(find.byType(Dialog), findsNothing);
      expect(find.byType(SimpleDialog), findsNothing);
      expect(key('filter-category'), findsNothing);
      expect(
        t
            .widget<DropdownButton<String>>(find.byType(DropdownButton<String>))
            .value,
        '照护',
      );
      expect(find.textContaining('仅自己可见'), findsNothing);
      expect(find.text('果果'), findsNothing);
      await chooseChild(t, '芽芽');
      await _hit(t, find.text('饮食'));
      await t.enterText(find.byType(TextField).first, '0');
      await _hit(t, find.text('保存'));
      expect(board.mutations, isEmpty);
      expect(find.textContaining('请输入 1 至'), findsOneWidget);
      await t.enterText(find.byType(TextField).first, '90');
      await t.pump();
      expect(find.textContaining('请输入 1 至'), findsNothing);
      await _hit(t, find.text('保存'));
      final body = board.mutations.single;
      expect(body['ref'], 'tie-芽芽');
      expect(body['familyId'], 'home');
      expect(body['elder'], true);
      expect(body['quantity'], 90);
      expect(body['unit'], '毫升');
      expect(body.containsKey('author'), false);
      expect(find.text('时光'), findsOneWidget);
      expect(find.text('芽芽'), findsOneWidget);
      expect(find.text('保存'), findsNothing);
      await t.pumpWidget(const SizedBox());
    });
    testWidgets('无可用孩子时，照护分类和新建均提示权限状态，恢复后重新可见', (t) async {
      final board = _CareBoard()..second = false;
      await _start(t, board);
      await _hit(t, key('filter-category'));
      await _hit(t, key('moment-care'));
      await _hit(t, find.textContaining('豆豆 · 排便'));
      board.enabled = false;
      await t.pump(const Duration(seconds: 6));
      await t.pumpAndSettle();
      expect(find.textContaining('家长已关闭'), findsOneWidget);
      expect(find.textContaining('豆豆'), findsNothing);
      expect(find.textContaining('阿远'), findsNothing);
      await _hit(t, find.byTooltip('新建记录'));
      await _hit(t, key('create-care'));
      expect(find.textContaining('家长已关闭'), findsOneWidget);
      expect(find.text('饮食'), findsNothing);
      board.enabled = true;
      await _hit(t, find.text('重新核对'));
      expect(find.text('饮食'), findsOneWidget);
      await _hit(t, find.byTooltip('返回'));
      expect(find.textContaining('豆豆 · 排便'), findsOneWidget);
      expect(board.mutations, isEmpty);
      await t.pumpWidget(const SizedBox());
    });
    testWidgets('另一孩子的开关变化不打断手头的记录，换账号立即清除输入', (t) async {
      final board = _CareBoard();
      await _start(t, board);
      await _hit(t, find.byTooltip('新建记录'));
      await _hit(t, key('create-care'));
      await chooseChild(t, '芽芽');
      await _hit(t, find.text('排便'));
      await t.enterText(find.byType(TextField), '未填完');
      board.enabled = false;
      await t.pump(const Duration(seconds: 6));
      await t.pumpAndSettle();
      expect(find.text('未填完'), findsOneWidget);
      expect(find.textContaining('豆豆'), findsNothing);
      IdentityRepository.sessionRevision.value++;
      await t.pumpAndSettle();
      expect(find.text('未填完'), findsNothing);
      expect(find.textContaining('芽芽'), findsNothing);
      expect(board.mutations, isEmpty);
      await t.pumpWidget(const SizedBox());
    });
    testWidgets('关闭权限时收起长辈输入和记录，其他孩子仍可见，恢复后原记录重新出现', (t) async {
      final board = _CareBoard();
      await _start(t, board);
      await _hit(t, find.byTooltip('新建记录'));
      await _hit(t, key('create-care'));
      await chooseChild(t, '豆豆');
      await _hit(t, find.text('排便'));
      await t.enterText(find.byType(TextField), '待提交');
      board.enabled = false;
      await t.pump(const Duration(seconds: 6));
      await t.pumpAndSettle();
      expect(find.textContaining('豆豆'), findsNothing);
      expect(find.textContaining('芽芽 · 排便'), findsOneWidget);
      expect(find.text('保存'), findsNothing);
      expect(board.mutations, isEmpty);
      board.enabled = true;
      await t.pump(const Duration(seconds: 6));
      await t.pumpAndSettle();
      expect(find.textContaining('豆豆 · 排便'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('照护页返回保留原有孩子筛选，不把草稿当成已保存记录', (t) async {
      final board = _CareBoard();
      await _start(t, board);
      await _hit(t, key('filter-category'));
      await _hit(t, key('moment-care'));
      await _hit(t, find.byTooltip('按孩子'));
      await _hit(t, find.text('芽芽'));
      await _hit(t, find.byTooltip('新建记录'));
      await _hit(t, key('create-care'));
      await chooseChild(t, '豆豆');
      await _hit(t, find.text('排便'));
      await t.enterText(find.byType(TextField), '未填完');
      await _hit(t, find.byTooltip('返回'));
      await _hit(t, find.text('放弃修改'));
      expect(find.text('芽芽'), findsOneWidget);
      expect(find.textContaining('豆豆'), findsNothing);
      expect(board.mutations, isEmpty);
      await t.pumpWidget(const SizedBox());
    });
    testWidgets('新建页可以从日记切到照护，唯一孩子直接选中，放弃或保留草稿', (t) async {
      final board = _CareBoard()..second = false;
      await _start(t, board);
      await _hit(t, key('filter-category'));
      await _hit(t, key('moment-diary'));
      await _hit(t, key('filter-sharing'));
      await _hit(t, key('sharing-sent'));
      await _hit(t, find.byTooltip('新建记录'));
      await _hit(t, key('create-diary'));
      Future<void> changeType(String label) async {
        await _hit(t, find.byType(DropdownButton<String>));
        await _hit(t, find.text(label).last);
      }

      await changeType('照护');
      expect(find.text('豆豆'), findsOneWidget);
      await _hit(t, find.text('排便'));
      await t.enterText(find.byType(TextField), '未保存的排便');
      await changeType('日记');
      await _hit(t, find.text('继续编辑'));
      expect(find.text('未保存的排便'), findsOneWidget);
      await changeType('日记');
      await _hit(t, find.text('放弃修改'));
      expect(find.text('未保存的排便'), findsNothing);
      await changeType('照护');
      await _hit(t, find.text('睡眠'));
      await t.enterText(find.byType(TextField), '35');
      await _hit(t, find.byTooltip('返回'));
      await _hit(t, find.text('放弃修改'));
      expect(find.text('我分享的'), findsOneWidget);
      expect(find.text('日记'), findsOneWidget);
      expect(board.mutations, isEmpty);
      await t.pumpWidget(const SizedBox());
    });
    testWidgets('更换孩子或照护类型不能带入前一份输入，窄屏也能保存', (t) async {
      await t.binding.setSurfaceSize(const Size(320, 620));
      addTearDown(() => t.binding.setSurfaceSize(null));
      final board = _CareBoard();
      await _start(t, board);
      await _hit(t, find.byTooltip('新建记录'));
      await _hit(t, key('create-care'));
      await chooseChild(t, '豆豆');
      await _hit(t, find.text('饮食'));
      await t.enterText(find.byType(TextField).first, '90');
      await _hit(t, find.text('睡眠'));
      await _hit(t, find.text('继续编辑'));
      expect(find.text('90'), findsOneWidget);
      await _hit(t, find.text('睡眠'));
      await _hit(t, find.text('放弃修改'));
      expect(find.text('90'), findsNothing);
      await t.enterText(find.byType(TextField), '30');
      await chooseChild(t, '芽芽');
      await _hit(t, find.text('放弃修改'));
      expect(find.text('30'), findsNothing);
      await t.enterText(find.byType(TextField), '40');
      await _hit(t, find.text('保存'));
      expect(board.mutations.single['ref'], 'tie-芽芽');
      expect(board.mutations.single['category'], 'sleep');
      expect(board.mutations.single['quantity'], 40);
      await t.pumpWidget(const SizedBox());
    });
    testWidgets('照护表单在应用离开前台后清空，不把未提交内容写入记录', (t) async {
      final board = _CareBoard()..second = false;
      await _start(t, board);
      await _hit(t, find.byTooltip('新建记录'));
      await _hit(t, key('create-care'));
      await _hit(t, find.text('排便'));
      await t.enterText(find.byType(TextField), '待保存');
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await t.pump();
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpAndSettle();
      expect(find.text('待保存'), findsNothing);
      expect(find.text('排便'), findsOneWidget);
      expect(board.mutations, isEmpty);
      await t.pumpWidget(const SizedBox());
    });
  }, skip: !serverRecordsEnabled);

  if (serverRecordsEnabled) {
    testWidgets('账号版换号关闭搜索并清除未提交查询，保留本人日记', checkPrivateSearch);
    testWidgets('旧页迟到的家庭文字和缩略图不回显，新账号可阅读自己的记录', (t) async {
      final pending = Completer<void>();
      final old = _Board()
        ..received = true
        ..delay = pending;
      final image = Completer<Uint8List?>();
      final revision = IdentityRepository.sessionRevision.value;
      await _start(t, old);
      expect(old.requested, isTrue);
      final bytes = (await rootBundle.load('assets/bud.png')).buffer
          .asUint8List();
      final oldPhoto = StoryPhoto(
        photo: null,
        digest: null,
        thumbnail: true,
        active: () => revision == IdentityRepository.sessionRevision.value,
        loadBytes: (_) => image.future,
      );
      final photoKey = GlobalKey();
      final overlay = Overlay.of(t.element(find.byType(Diary)));
      final entry = OverlayEntry(
        builder: (_) => SizedBox(key: photoKey, child: oldPhoto),
      );
      overlay.insert(entry);
      await t.pump();
      expect(find.byIcon(Icons.image_outlined), findsWidgets);
      IdentityRepository.sessionRevision.value++;
      await t.pump();
      pending.complete();
      image.complete(bytes);
      await t.pumpAndSettle();
      expect(find.text('纸船', skipOffstage: false), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(photoKey),
          matching: find.byType(RawImage),
        ),
        findsNothing,
      );
      entry.remove();
      entry.dispose();
      const next = 'YY0000000002';
      await diaryRows(
        next,
        append: {
          'kind': '日记',
          'title': '新家散步',
          'body': '新家小桥',
          'time': DateTime.now().toIso8601String(),
          'author': next,
          'subject': '自己',
        },
      );
      final repo = _Account(ApiClient(_Board()), next);
      await t.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            identityProvider.overrideWithValue(repo),
            letterRepository.overrideWithValue(repo),
          ],
          child: MaterialApp(
            theme: yangTheme(),
            home: ForegroundHost(
              unlocked: () => true,
              child: const Diary(
                embedded: true,
                initialView: DiaryView.history,
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('纸船'), findsNothing);
      await _hit(t, find.text('新家散步'));
      expect(find.text('新家小桥'), findsOneWidget);
      expect(find.text('家人的正文'), findsNothing);
    });
  }
  group('时光筛选', () {
    Finder key(String name) => find.byKey(ValueKey(name));
    testWidgets('记录方式仅出现在新建页，语音可追加且不会自行保存', (t) async {
      await t.binding.setSurfaceSize(const Size(320, 740));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await _start(t, _Board());
      await _hit(t, key('filter-category'));
      await _hit(t, key('moment-todo'));
      expect(find.text('语音输入'), findsNothing);
      await _hit(t, find.byTooltip('新建记录'));
      expect(find.text('语音输入'), findsNothing);
      await _hit(t, key('create-todo'));
      expect(find.text('票据识别'), findsNothing);
      await t.enterText(find.byType(TextFormField), '下班');
      await _hit(t, find.text('语音输入'));
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.text('下班'), findsOneWidget);
      await _hit(t, find.text('语音输入'));
      const channel = MethodChannel('yangyang/voice');
      final messenger = t.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => call.method == 'listen' ? '取花' : null,
      );
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await _hit(t, find.text('开始本机转写（替换文字）'));
      await _hit(t, find.text('追加到待办'));
      expect(find.text('下班，取花'), findsOneWidget);
      expect(await todoRows(_owner), isEmpty);
      await _hit(t, find.text('保存待办'));
      expect((await todoRows(_owner)).single.title, '下班，取花');
      expect(find.text('语音输入'), findsNothing);
    });
    testWidgets('记录方式只在账目中显示票据，取消保留原稿，核对后只替换金额', (t) async {
      await t.binding.setSurfaceSize(const Size(320, 740));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await _start(t, _Board());
      await _hit(t, key('filter-category'));
      await _hit(t, key('moment-money'));
      expect(find.text('票据识别'), findsNothing);
      await _hit(t, find.byTooltip('新建记录'));
      await _hit(t, key('create-money'));
      expect(find.text('语音输入'), findsNothing);
      await t.enterText(key('entryDetail'), '11');
      await t.enterText(key('entryBody'), '买花');
      await _hit(t, find.text('票据识别'));
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.text('11'), findsOneWidget);
      await _hit(t, find.text('票据识别'));
      const channel = MethodChannel('yangyang/reminders');
      final messenger = t.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => switch (call.method) {
          'journalPhoto' => Uint8List(1),
          'receiptOCR' => '商户：虚构花店\n实付：13.40',
          _ => null,
        },
      );
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await _hit(t, find.text('选票据照片识别'));
      expect(find.text('虚构花店'), findsOneWidget);
      await _hit(t, find.text('已核对商户和实付金额'));
      await _hit(t, find.text('替换草稿金额'));
      expect(find.text('13.40'), findsOneWidget);
      expect(find.text('买花'), findsOneWidget);
      expect(find.text('新建记录'), findsOneWidget);
    });
    testWidgets('记录方式只在健康中新建时显示常用记录，返回保留体温', (t) async {
      await t.binding.setSurfaceSize(const Size(320, 740));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await _start(t, _Board());
      await _hit(t, key('filter-category'));
      await _hit(t, key('moment-health'));
      expect(find.text('常用记录'), findsNothing);
      await _hit(t, find.byTooltip('新建记录'));
      await _hit(t, key('create-health'));
      await t.enterText(key('entryDetail'), '36.5');
      await _hit(t, find.text('常用记录'));
      expect(find.text('常用记录'), findsOneWidget);
      expect(find.text('新建记录'), findsNothing);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.text('36.5'), findsOneWidget);
    });
    for (final (type, name, action) in [
      ('todo', '待办', '保存待办'),
      ('anniversary', '纪念日', '保存纪念日'),
      ('letter', '未来的信', '封存信件'),
    ]) {
      testWidgets('统一新建：$name 在完整页面填写，放弃返回原筛选', (t) async {
        await _start(t, _Board());
        await _hit(t, key('filter-category'));
        await _hit(t, key('moment-diary'));
        await _hit(t, key('filter-sharing'));
        await _hit(t, key('sharing-sent'));
        await _hit(t, find.byTooltip('新建记录'));
        await _hit(t, key('create-$type'));
        expect(find.text('新建记录'), findsOneWidget);
        expect(find.byType(BottomSheet), findsNothing);
        expect(key('filter-category'), findsNothing);
        expect(find.byType(DropdownButton<String>), findsOneWidget);
        expect(
          t
              .widget<DropdownButton<String>>(
                find.byType(DropdownButton<String>),
              )
              .value,
          name,
        );
        expect(find.text(action), findsOneWidget);
        expect(find.text('取消写信'), findsNothing);
        await t.enterText(find.byType(TextField), '未保存的内容');
        await _hit(t, find.byTooltip('返回'));
        await _hit(t, find.text('继续编辑'));
        expect(find.text('未保存的内容'), findsOneWidget);
        await _hit(t, find.byTooltip('返回'));
        await _hit(t, find.text('放弃修改'));
        expect(find.text('时光'), findsOneWidget);
        expect(find.text('我分享的'), findsOneWidget);
        expect(find.text('日记'), findsOneWidget);
        expect(find.text('未保存的内容'), findsNothing);
      });
    }
    testWidgets('统一新建：切换类型时保留或放弃输入，不能误存为普通记录', (t) async {
      await _start(t, _Board());
      await _hit(t, find.byTooltip('新建记录'));
      await _hit(t, key('create-diary'));
      Future<void> select(String type) async {
        await _hit(t, find.byType(DropdownButton<String>));
        await _hit(t, find.text(type).last);
      }

      await select('待办');
      await _hit(t, find.byTooltip('清除日期'));
      await select('纪念日');
      await _hit(t, find.text('继续编辑'));
      expect(find.text('添加日期'), findsOneWidget);
      await select('纪念日');
      await _hit(t, find.text('放弃修改'));
      expect(find.text('纪念日名称'), findsOneWidget);
      await _hit(t, find.text('提前 1 天'));
      await select('未来的信');
      await _hit(t, find.text('放弃修改'));
      await t.enterText(key('letter-body'), '只写进信里');
      await select('日记');
      await _hit(t, find.text('放弃修改'));
      expect(key('entryBody'), findsOneWidget);
      expect(find.text('只写进信里'), findsNothing);
      expect(find.text('封存信件'), findsNothing);
      await _hit(t, find.byTooltip('返回'));
      expect(find.text('时光'), findsOneWidget);
    });

    testWidgets('统一新建：从信件列表退出写信不遗留正文', (t) async {
      await _start(t, _Board());
      await _hit(t, key('filter-category'));
      await _hit(t, key('moment-letter'));
      expect(key('letter-body'), findsNothing);
      await _hit(t, find.byTooltip('新建记录'));
      await _hit(t, key('create-letter'));
      await t.enterText(key('letter-body'), '只给明天');
      await _hit(t, find.byTooltip('返回'));
      await _hit(t, find.text('放弃修改'));
      expect(key('letter-body'), findsNothing);
      await _hit(t, find.byTooltip('新建记录'));
      await _hit(t, key('create-letter'));
      expect(key('letter-body'), findsOneWidget);
      expect(find.text('只给明天'), findsNothing);
      await _hit(t, find.byTooltip('返回'));
      expect(find.text('时光'), findsOneWidget);
    });

    testWidgets('统一新建：保存待办回到目标分类和日期，列表不自动打开表单', (t) async {
      await _start(t, _Board());
      await _hit(t, key('filter-date'));
      await _hit(t, key('date-yesterday'));
      await _hit(t, find.byTooltip('新建记录'));
      await _hit(t, key('create-todo'));
      await _hit(t, find.text('保存待办'));
      expect(find.text('请填写待办内容'), findsOneWidget);
      await t.enterText(find.byType(TextField), '去取快递');
      await _hit(t, find.text('保存待办'));
      expect(find.text('时光'), findsOneWidget);
      expect(find.text('去取快递'), findsOneWidget);
      expect(find.text('新建记录'), findsNothing);
      expect(find.text('保存待办'), findsNothing);
      expect((await todoRows(_owner)).single.title, '去取快递');
    });

    testWidgets('待办从分类和全部记录进入同一编辑页，返回可放弃，保存不新增', (t) async {
      await _start(t, _Board());
      await _hit(t, find.byTooltip('新建记录'));
      await _hit(t, key('create-todo'));
      await t.enterText(find.byType(TextField), '取鲜花');
      await _hit(t, find.text('保存待办'));
      final original = (await todoRows(_owner)).single;
      for (final overview in [false, true]) {
        if (overview) await _hit(t, key('reset-filters'));
        await _hit(t, find.text('取鲜花'));
        expect(find.text('待办详情'), findsOneWidget);
        expect(find.text('修改时间与提醒'), findsNothing);
        await _hit(t, find.text('修改记录'));
        expect(find.text('编辑记录'), findsOneWidget);
        expect(find.byType(BottomSheet), findsNothing);
        expect(find.text('取鲜花'), findsOneWidget);
        expect(find.text('到期时间'), findsOneWidget);
        expect(find.byType(DropdownButton<String>), findsNothing);
        await t.enterText(find.byType(TextField), '取花和花瓶');
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        if (overview) {
          await _hit(t, find.text('继续编辑'));
          expect(find.text('取花和花瓶'), findsOneWidget);
          await _hit(t, find.text('保存修改'));
          expect(find.text('取花和花瓶'), findsOneWidget);
        } else {
          await _hit(t, find.text('放弃修改'));
          expect(find.text('取鲜花'), findsOneWidget);
        }
        expect(find.text('待办详情'), findsOneWidget);
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        expect(find.text('时光'), findsOneWidget);
      }
      final updated = (await todoRows(_owner)).single;
      expect(updated.title, '取花和花瓶');
      expect(updated.id, original.id);
      expect(updated.due, original.due);
      expect(find.text('取花和花瓶'), findsOneWidget);
    });

    testWidgets('不同分类共用一行和详情底栏，清单勾选后仍在详情且更新列表', (t) async {
      await _start(t, _Board(), mixed: true);
      for (final (name, kind, value) in [
        ('午餐', '账目', '¥36.80'),
        ('晨起', '健康', '36.5 ℃'),
        ('周末采购', '购物清单', '0/1'),
      ]) {
        final tile = find.ancestor(
          of: find.text(name),
          matching: find.byType(Card),
        );
        Finder inside(Finder target) =>
            find.descendant(of: tile, matching: target);
        expect(
          inside(find.byIcon(Icons.chevron_right_rounded)),
          findsOneWidget,
        );
        expect(inside(find.byIcon(Icons.lock_outline_rounded)), findsOneWidget);
        expect(inside(find.text(value)), findsOneWidget);
        expect(t.getSize(tile).height, lessThan(80));
        expect(find.text('鲜花'), findsNothing);
        await _hit(t, find.text(name));
        expect(find.text('$kind详情'), findsOneWidget);
        for (final text in ['管理分享', '修改记录', '删除记录']) {
          expect(find.text(text), findsOneWidget);
        }
        if (kind == '购物清单') {
          await _hit(t, find.text('鲜花'));
          expect(
            t.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
            isTrue,
          );
        }
        await t.pageBack();
        await t.pumpAndSettle();
      }
      expect(find.text('1/1'), findsOneWidget);
    });
    testWidgets('默认今天全类，日期与分类独立选择，重置恢复今天且清掉关键词', (t) async {
      await _start(t, _Board(), title: '今日晴', history: true);
      expect(find.text('今天'), findsOneWidget);
      expect(find.text('全部分类'), findsOneWidget);
      expect(find.text('所有日期'), findsNothing);
      expect(key('moment-diary'), findsNothing);
      expect(find.text('今日晴'), findsOneWidget);
      expect(find.text('昨日散步'), findsNothing);
      expect(find.text('重置'), findsNothing);
      await _hit(t, key('filter-date'));
      await _hit(t, key('date-yesterday'));
      expect(find.text('今日晴'), findsNothing);
      expect(find.text('昨日散步'), findsOneWidget);
      expect(find.text('河畔约会'), findsOneWidget);
      await _hit(t, key('filter-category'));
      await _hit(t, key('moment-diary'));
      expect(find.text('昨天'), findsOneWidget);
      expect(find.text('昨日散步'), findsOneWidget);
      expect(find.text('河畔约会'), findsNothing);
      await _hit(t, key('filter-date'));
      await _hit(t, key('date-all'));
      expect(find.text('今日晴'), findsOneWidget);
      expect(find.text('昨日散步'), findsOneWidget);
      expect(find.text('河畔约会'), findsNothing);
      await _hit(t, find.byTooltip('搜索时光'));
      await t.enterText(find.byType(TextFormField), '散步');
      await _hit(t, find.text('搜索'));
      expect(find.text('今日晴'), findsNothing);
      await _hit(t, key('filter-category'));
      await _hit(t, key('moment-all'));
      expect(find.text('所有日期'), findsOneWidget);
      expect(find.text('昨日散步'), findsOneWidget);
      expect(find.text('今日晴'), findsNothing);
      await _hit(t, find.text('重置'));
      expect(find.text('今日晴'), findsOneWidget);
      expect(find.text('昨日散步'), findsNothing);
      expect(find.text('全部分类'), findsOneWidget);
      expect(find.text('重置'), findsNothing);
    });
    testWidgets('我分享的与日期、分类和搜索取交集，重置恢复默认', (t) async {
      await _start(
        t,
        _Board(),
        title: '今日晴',
        shared: true,
        history: true,
        mixed: true,
      );
      expect(find.text('分享范围'), findsOneWidget);
      await _hit(t, key('filter-sharing'));
      await _hit(t, find.text('我分享的'));
      expect(find.text('今日晴'), findsOneWidget);
      expect(find.text('午餐'), findsNothing);
      await _hit(t, key('filter-date'));
      await _hit(t, key('date-yesterday'));
      expect(find.text('昨日散步'), findsNothing);
      expect(find.text('今日晴'), findsNothing);
      await _hit(t, find.text('查看所有日期'));
      await _hit(t, key('filter-category'));
      await _hit(t, key('moment-money'));
      expect(find.text('午餐'), findsNothing);
      expect(find.text('今日晴'), findsNothing);
      await _hit(t, key('filter-category'));
      await _hit(t, key('moment-diary'));
      expect(find.text('今日晴'), findsOneWidget);
      expect(find.text('昨日散步'), findsNothing);
      await _hit(t, find.byTooltip('搜索时光'));
      await t.enterText(find.byType(TextFormField), '昨日');
      await _hit(t, find.text('搜索'));
      expect(find.text('今日晴'), findsNothing);
      expect(find.text('昨日散步'), findsNothing);
      await _hit(t, key('reset-filters'));
      expect(find.text('今天'), findsOneWidget);
      expect(find.text('全部分类'), findsOneWidget);
      expect(find.text('分享范围'), findsOneWidget);
      expect(find.text('午餐'), findsOneWidget);
    });
    testWidgets('已停止的文字不再算我分享的，退出筛选仍保留原件', (t) async {
      await _start(t, _Board(), title: '已收回', shared: true, stopped: true);
      await _hit(t, key('filter-sharing'));
      await _hit(t, key('sharing-sent'));
      expect(find.text('已收回'), findsNothing);
      await _hit(t, key('filter-sharing'));
      await _hit(t, key('sharing-all'));
      expect(find.text('已收回'), findsOneWidget);
    });
    testWidgets('我分享的只列出已发出的待办，排除草稿和待核对的指派', (t) async {
      await _start(t, _Board(), tasks: true);
      await _hit(t, key('filter-sharing'));
      await _hit(t, key('sharing-sent'));
      expect(find.text('任务sent'), findsOneWidget);
      expect(find.textContaining('任务draft'), findsNothing);
      expect(find.textContaining('任务retry'), findsNothing);
      await _hit(t, key('filter-category'));
      await _hit(t, key('moment-todo'));
      expect(find.text('任务sent'), findsOneWidget);
      expect(find.textContaining('任务draft'), findsNothing);
      expect(find.textContaining('任务retry'), findsNothing);
    });
    testWidgets('全部分类按拆信日列出信封，选日记时隐藏信件', (t) async {
      final today = DateTime.now();
      final board = _Board()
        ..envelopes = [
          for (final i in [0, 1])
            LetterInfo(
              letter: 'letter-$i',
              version: 1,
              day: letterDay(DateTime(today.year, today.month, today.day + i)),
              opensMs: DateTime(
                today.year,
                today.month,
                today.day + i,
              ).millisecondsSinceEpoch,
              state: 'sealed',
            ),
        ];
      await _start(t, board);
      expect(key('timeline-letter-letter-0'), findsOneWidget);
      expect(key('timeline-letter-letter-1'), findsNothing);
      await _hit(t, key('filter-date'));
      await _hit(t, key('date-all'));
      expect(key('timeline-letter-letter-1'), findsOneWidget);
      await _hit(t, key('timeline-letter-letter-1'));
      expect(find.text('未来的信详情'), findsOneWidget);
      expect(find.text('到期后可拆阅'), findsOneWidget);
      expect(find.text('拆阅'), findsNothing);
      expect(find.text('管理分享'), findsNothing);
      await t.pageBack();
      await t.pumpAndSettle();
      expect(find.text('所有日期'), findsOneWidget);
      expect(find.text('全部分类'), findsOneWidget);

      await _hit(t, key('filter-category'));
      await _hit(t, key('moment-diary'));
      expect(key('timeline-letter-letter-0'), findsNothing);
    });
  }, skip: !serverRecordsEnabled);

  group('时光日记单行入口', () {
    testWidgets('全部记录和日记均为单行，点击时间阅读，取消修改返回当前分类', (t) async {
      await _start(t, _Board());
      for (final category in ['全部记录', '日记']) {
        if (category == '日记') {
          await _hit(t, find.byKey(const ValueKey('filter-category')));
          await _hit(t, find.byKey(const ValueKey('moment-diary')));
        }
        final title = find.text('未命名日记');
        final tile = find.ancestor(of: title, matching: find.byType(Card));
        Finder inside(Finder f) => find.descendant(of: tile, matching: f);
        expect(inside(find.byIcon(Icons.expand_more)), findsNothing);
        expect(
          inside(find.byIcon(Icons.chevron_right_rounded)),
          findsOneWidget,
        );
        expect(inside(find.byIcon(Icons.lock_outline_rounded)), findsOneWidget);
        expect(inside(find.textContaining('仅自己')), findsNothing);
        expect(
          t.getCenter(title).dy,
          closeTo(t.getCenter(inside(find.text('15:19'))).dy, 1),
        );
        expect(find.text(_body), findsNothing);
        expect(find.text('管理分享'), findsNothing);
        await _hit(t, inside(find.text('15:19')));
        expect(find.text(_body), findsOneWidget);
        expect(find.text('本人署名 · $_owner'), findsOneWidget);
        final share = find.text('管理分享');
        final edit = find.text('修改记录');
        final remove = find.text('删除记录');
        expect(t.getCenter(share).dy, t.getCenter(edit).dy);
        expect(t.getCenter(remove).dy, t.getCenter(edit).dy);
        expect(t.getCenter(share).dx, lessThan(t.getCenter(edit).dx));
        expect(t.getCenter(edit).dx, lessThan(t.getCenter(remove).dx));
        if (category == '全部记录') {
          await t.pageBack();
          await t.pumpAndSettle();
        } else {
          await _hit(t, edit);
          expect(find.text('保存修改'), findsOneWidget);
          await _hit(t, find.text('取消修改'));
        }
        expect(find.text(_body), findsNothing);
        expect(title, findsOneWidget);
      }
    });

    testWidgets('长标题单行省略，共享对象只在详情出现，取消删除保留详情', (t) async {
      addTearDown(t.view.reset);
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(320, 750);
      t.platformDispatcher.textScaleFactorTestValue = 1.5;
      const title = '风筝飞过麦田和远处的山谷，那天我们沿着溪流走得很远';
      await _start(t, _Board(), title: title, shared: true);
      expect(find.textContaining('小林'), findsNothing);
      expect(t.widget<Text>(find.text(title)).maxLines, 1);
      await _hit(t, find.byIcon(Icons.people_outline_rounded));
      expect(find.textContaining('已分享给小林'), findsOneWidget);
      await _hit(t, find.text('管理分享'));
      expect(find.text('停止分享'), findsOneWidget);
      await _hit(t, find.byType(CloseButton));
      await _hit(t, find.text('删除记录'));
      await _hit(t, find.text('取消'));
      expect(find.text(_body), findsOneWidget);
      await _hit(t, find.text('删除记录'));
      await _hit(t, find.text('永久删除'));
      expect(find.text(_body), findsNothing);
      expect(find.text(title), findsNothing);
      expect(await diaryRows(_owner), isEmpty);
      expect(t.takeException(), isNull);
    });

    testWidgets('旧记录停止分享后显示锁，仍可管理分享、修改和删除', (t) async {
      await _start(t, _Board(), shared: true, stopped: true);
      expect(find.textContaining('小林'), findsNothing);
      await _hit(t, find.byIcon(Icons.lock_outline_rounded));
      expect(find.textContaining('分享已停止'), findsOneWidget);
      expect(find.textContaining('无法再次分享'), findsNothing);
      for (final label in ['管理分享', '修改记录', '删除记录']) {
        final button = t.widget<TextButton>(
          find.widgetWithText(TextButton, label),
        );
        expect(button.onPressed, isNotNull);
      }
    });

    testWidgets('阅读时记录已有更新，删除失败的提示在详情可见', (t) async {
      await _start(t, _Board());
      await _hit(t, find.text('未命名日记'));
      final saved = (await diaryRows(_owner)).single;
      await diaryRows(
        _owner,
        edit: (
          id: saved['id'] as String,
          version: saved['version'] ?? 0,
          active: () => true,
          text: '更新后的正文',
        ),
      );
      await _hit(t, find.text('删除记录'));
      await _hit(t, find.text('永久删除'));
      expect((await diaryRows(_owner)).single['body'], '更新后的正文');
      expect(find.text('删除未完成，请重新打开核对'), findsOneWidget);
    });

    testWidgets('家人的清单与自己共用行样式，详情不能修改或再次分享', (t) async {
      final board = _Board()
        ..received = true
        ..receivedContent =
            '购物清单 · ${minuteLabel(DateTime.now())}\n已购 苹果\n待购 牛奶\n早餐采购';
      await _start(t, board);
      expect(find.text('1/2'), findsOneWidget);
      expect(find.text('牛奶'), findsNothing);
      await _hit(t, find.text('早餐采购'));
      expect(find.text('购物清单详情'), findsOneWidget);
      expect(find.text('小林分享给你'), findsOneWidget);
      expect(find.text('牛奶'), findsOneWidget);
      expect(find.byType(CheckboxListTile), findsNothing);
      expect(find.text('修改记录'), findsNothing);
      expect(find.text('管理分享'), findsNothing);
      expect(find.text('删除记录'), findsNothing);
    });
    testWidgets('家人分享只读，撤回时自动关闭阅读页', (t) async {
      final board = _Board()..received = true;
      await _start(t, board);
      expect(find.text('家人的正文'), findsNothing);
      expect(find.textContaining('小林'), findsNothing);
      await _hit(t, find.text('纸船'));
      expect(find.text('家人的正文'), findsOneWidget);
      expect(find.textContaining('小林分享给你'), findsOneWidget);
      for (final label in ['管理分享', '修改记录', '删除记录']) {
        expect(find.text(label), findsNothing);
      }
      board.received = false;
      await t.pump(const Duration(seconds: 9));
      await t.pumpAndSettle();
      expect(find.text('家人的正文'), findsNothing);
      expect(find.text('纸船'), findsNothing);
    });
  }, skip: !serverRecordsEnabled);
}

Future<void> checkPrivateSearch(WidgetTester t) async {
  await _start(t, _Board(), title: '豆苗日记');
  expect(find.text('豆苗日记'), findsOneWidget);
  await _hit(t, find.byTooltip('搜索时光'));
  await t.enterText(find.byType(TextField).last, '豆苗');
  await _hit(t, find.text('搜索'));
  expect(find.text('豆苗日记'), findsOneWidget);
  await _hit(t, find.byTooltip('搜索时光'));
  expect(find.text('豆苗'), findsWidgets);
  IdentityRepository.sessionRevision.value++;
  await t.pumpAndSettle();
  expect(find.text('搜索当前时光'), findsNothing);
  expect(find.textContaining('豆苗'), findsNothing);
  expect((await diaryRows(_owner)).single['body'], _body);
  expect(await diaryRows('YY0000000002'), isEmpty);
}

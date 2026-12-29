import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';
import 'package:material_ui/material_ui.dart';

import 'family_support.dart';

const _me = {'nickname': '小禾', 'yangyangId': 'YY0000000001'};
const _partner = {'nickname': '阿远', 'yangyangId': 'YY0000000002'};
Map<String, Object> _family(String id, String name, String child) => {
  'familyId': id,
  'name': name,
  'rosterVersion': 1,
  'members': [
    {'profile': _me, 'relation': 'me'},
    {'profile': _partner, 'relation': 'partner'},
  ],
  'children': [
    if (child.isNotEmpty)
      {
        'nickname': child,
        'childRef': 'kid-$id',
        'parentNickname': '小禾',
        'parentRole': 'mother',
        'linkedElders': [],
        'pendingElderInvitations': [],
        'otherParents': [],
        'parentContacts': [],
        'canInviteElder': true,
        'canInviteParent': true,
        'canInviteJoint': false,
        'parentInvitations': [],
      },
  ],
};
Future<void> _open(
  WidgetTester t,
  List<Map<String, Object>> homes, {
  List<Map<String, String>> spaces = const [],
}) => openFamily(t, (req) async {
  final data = switch (req.url.path) {
    '/v1/me' => _me,
    '/v1/families' => {'items': homes},
    '/v1/partner-invitations' => {'items': [], 'history': []},
    '/v1/rosters' ||
    '/v1/departures' ||
    '/v1/elder-invitations' ||
    '/v1/elder-families' ||
    '/v1/child-roles' => {'items': []},
    _ => throw StateError(req.url.path),
  };
  return Response.bytes(utf8.encode(jsonEncode(data)), 200);
}, spaces: spaces);
void main() {
  testWidgets('只有普通成员原家时直接显示，不提供管理或切换', (t) async {
    await _open(
      t,
      [],
      spaces: const [
        {
          'familyId': 'original',
          'name': '七人原家',
          'names': '豆豆',
          'member': 'local-ref',
        },
      ],
    );
    expect(find.text('七人原家'), findsOneWidget);
    expect(find.textContaining('普通成员 · 豆豆'), findsOneWidget);
    expect(find.text('家庭管理'), findsNothing);
    expect(find.text('切换家庭'), findsNothing);
    expect(find.text('邀请伴侣'), findsOneWidget);
  });
  testWidgets('另一小家有待确认邀请时可直接进入，仍可切换回原家庭', (t) async {
    final pending = _family('bbbbbb02', '我们的小家', '小满');
    final child = (pending['children'] as List).single as Map;
    child['canInviteParent'] = false;
    child['parentInvitations'] = [
      {
        'invitationId': 'incoming',
        'direction': 'received',
        'kind': 'parent',
        'recipientAgreed': false,
        'canReview': false,
        'expiresAt': '2031-01-01T00:00:00Z',
      },
    ];
    await _open(t, [_family('aaaaaa01', '我们的小家', '豆豆'), pending]);
    await tapText(t, '小满有邀请待确认');
    expect(find.text('确认亲子关系'), findsOneWidget);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('豆豆'), findsNothing);
    await tapText(t, '切换家庭');
    await tapText(t, '编号 aaaaaa');
    expect(find.text('确认亲子关系'), findsNothing);
    expect(find.text('另有 1 个家庭有邀请'), findsOneWidget);
    expect(find.text('豆豆'), findsOneWidget);
  });
  testWidgets('已确认的两位家长在孩子收起时都可见', (t) async {
    final h = _family('aaaaaa01', '我们的小家', '豆豆');
    final child = (h['children'] as List).single as Map;
    child['otherParents'] = [
      {'nickname': '阿远', 'role': 'father'},
    ];
    child['canInviteParent'] = false;
    await _open(t, [h]);
    expect(find.text('邀请长辈'), findsNothing);
    expect(find.text('孩子的档案'), findsNothing);
    expect(find.text('添加孩子'), findsNothing);
    for (final name in ['小禾', '阿远', '豆豆']) {
      expect(t.getCenter(find.text(name)).dy, t.getCenter(find.text('小禾')).dy);
    }
    await tapText(t, '家庭管理');
    expect(find.text('小禾是妈妈'), findsOneWidget);
    expect(find.text('阿远是爸爸'), findsOneWidget);
    await tapText(t, '豆豆');
    expect(find.text('邀请长辈'), findsOneWidget);
    expect(find.text('阿远是爸爸'), findsOneWidget);
  });

  testWidgets('按孩子显示长辈照护权限，待确认的邀请不算已加入', (t) async {
    final home = _family('home', '我们的小家', '豆豆');
    final children = home['children'] as List;
    final first = children.single as Map;
    first['pendingElderInvitations'] = [
      {'invitationId': 'pending'},
    ];
    children.add({
      ...Map<String, Object>.from(first),
      'nickname': '小满',
      'childRef': 'kid-2',
      'pendingElderInvitations': [],
      'linkedElders': [
        {
          'profile': {'nickname': '云姨', 'yangyangId': 'YY0000000003'},
          'role': 'maternal_grandmother',
          'invitationTail': '123456',
        },
      ],
    });
    await _open(t, [home]);
    await tapText(t, '家庭管理');
    await tapText(t, '豆豆');
    expect(find.textContaining('照护权限'), findsNothing);
    expect(find.text('邀请长辈'), findsOneWidget);
    await tapText(t, '小满');
    expect(find.text('长辈照护权限'), findsOneWidget);
    expect(find.text('照护权限'), findsNothing);
    expect(find.textContaining('云姨 · 姥姥'), findsOneWidget);
    await tapText(t, '小满');
    expect(find.textContaining('照护权限'), findsNothing);
  });

  testWidgets('缺少监护核验时不显示可发送的代管按钮', (t) async {
    final h = _family('aaaaaa01', '我们的小家', '豆豆');
    final child = (h['children'] as List).single as Map;
    child['canInviteParent'] = false;
    child['canInviteJoint'] = true;
    child['jointNeedsVerification'] = true;
    await _open(t, [h]);
    await tapText(t, '豆豆');
    expect(find.text('邀请共同代管'), findsNothing);
    expect(find.text('共同代管需先核实监护人身份'), findsOneWidget);
    expect(find.text('邀请长辈'), findsOneWidget);
  });
  testWidgets('未建家优先显示三种起步方式，退出记录和服务收起', (t) async {
    await _open(t, []);
    for (final name in ['邀请伴侣', '为孩子建家', '扫码或输入邀请码', '更多服务']) {
      expect(find.text(name), findsOneWidget);
    }
    for (final name in ['家庭管理', '孩子的档案', '照护权限', '共同领证日']) {
      expect(find.text(name), findsNothing);
    }
    await tapText(t, '更多服务');
    expect(find.text('孩子的档案'), findsOneWidget);
    expect(find.textContaining('照护权限'), findsNothing);
  });
  testWidgets('已有家庭只在需要时展开孩子与权限，邀请和伴侣设置不堆在首页', (t) async {
    await _open(t, [_family('home', '我们的小家', '豆豆')]);
    for (final name in [
      '邀请伴侣',
      '共同领证日',
      '伴侣关系',
      '家长与孩子',
      '给宝宝留出生故事',
      '邀请另一位家长',
      '照护权限',
      '长辈照护权限',
      '共享与权限',
    ]) {
      expect(find.text(name), findsNothing, reason: name);
    }
    for (final name in ['家庭管理', '家庭关系', '豆豆']) {
      expect(find.text(name), findsOneWidget);
    }
    await tapText(t, '豆豆');
    expect(find.textContaining('照护权限'), findsNothing);
    expect(find.text('孩子的档案'), findsOneWidget);
    expect(find.text('添加孩子'), findsOneWidget);
    expect(find.text('邀请另一位家长'), findsOneWidget);
    expect(find.text('邀请长辈'), findsOneWidget);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('照护与共享'), findsNothing);
    expect(find.text('共享与权限'), findsNothing);
    await t.tap(find.byTooltip('邀请记录'));
    await t.pumpAndSettle();
    expect(find.text('邀请伴侣'), findsOneWidget);
    expect(find.text('扫码或输入邀请码'), findsOneWidget);
    expect(find.text('亲子邀请'), findsOneWidget);
  });
  testWidgets('同名小家按家庭编号切换，刷新顺序变化和退出后不会停在原家庭', (t) async {
    final first = _family('aaaaaa01', '我们的小家', '豆豆');
    final second = _family('bbbbbb02', '我们的小家', '小满');
    final homes = [first, second];
    await _open(t, homes);
    expect(find.text('豆豆'), findsOneWidget);
    expect(find.text('小满'), findsNothing);
    await tapText(t, '切换家庭');
    await tapText(t, '编号 bbbbbb');
    expect(find.text('豆豆'), findsNothing);
    expect(find.text('小满'), findsOneWidget);
    homes
      ..clear()
      ..addAll([second, first]);
    await t.tap(find.byTooltip('刷新邀请'));
    await t.pumpAndSettle();
    expect(find.text('小满'), findsOneWidget);
    homes.remove(second);
    await t.tap(find.byTooltip('刷新邀请'));
    await t.pumpAndSettle();
    expect(find.text('豆豆'), findsOneWidget);
    expect(find.text('小满'), findsNothing);
    expect(find.text('切换家庭'), findsNothing);
  });
  testWidgets('窄屏与长家庭名不溢出，档案页先列权限、按需展开绑定操作', (t) async {
    t.view.physicalSize = const Size(320, 660);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await _open(t, [_family('aaaaaa01', '我们一起生活的这个温暖的小家庭', '小满')]);
    await tapText(t, '家庭管理');
    await tapText(t, '孩子的档案');
    expect(find.text('暂无可查看的孩子档案'), findsOneWidget);
    expect(find.text('为原档案绑定本人账号'), findsNothing);
    await tapText(t, '绑定账号或沿用档案');
    expect(find.text('在另一个家沿用档案'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}

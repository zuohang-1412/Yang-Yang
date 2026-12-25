import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/family/presentation/family_card.dart';
import 'package:yangyang/main.dart' as client;

import 'accounts.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('手机号密码注册、设备会话恢复和退出', (tester) async {
    const nickname = String.fromEnvironment('YY_NICKNAME', defaultValue: '小禾');
    const phone = String.fromEnvironment('YY_PHONE');
    const returning = bool.fromEnvironment('YY_RETURNING');
    const partnerId = String.fromEnvironment('YY_PARTNER_ID');
    const familyPartner = String.fromEnvironment('YY_FAMILY_PARTNER');
    const checkWithdrawn = bool.fromEnvironment('YY_CHECK_WITHDRAWN');
    const withdrawAndResend = bool.fromEnvironment('YY_WITHDRAW_AND_RESEND');
    const checkRoles = bool.fromEnvironment('YY_CHECK_CHILD_ROLES');
    const addChild = bool.fromEnvironment('YY_ADD_CHILD');
    const hold = int.fromEnvironment('YY_SCREEN_SECONDS');
    expect(phone, matches(r'^1[3-9][0-9]{9}$'));

    Future<void> tap(Finder finder) async {
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle(const Duration(milliseconds: 250));
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
      await tester.tap(finder.hitTestable());
      await tester.pumpAndSettle();
    }

    Future<void> openCare() async {
      if (find.byTooltip('刷新邀请').evaluate().isEmpty) {
        await tap(find.text('家人').last);
      }
      if (find.text('照护权限').evaluate().isEmpty) {
        await tap(find.text('照护与共享'));
      }
      await tap(find.text('照护权限'));
    }

    Future<void> openArchive() async {
      final archive = find.text('孩子的档案');
      final manage = find.text('家庭管理');
      final more = find.text('更多服务');
      if (archive.evaluate().isEmpty &&
          manage.evaluate().isEmpty &&
          more.evaluate().isEmpty) {
        await tap(find.text('家人').last);
      }
      if (archive.evaluate().isEmpty) {
        await tap(manage.evaluate().isNotEmpty ? manage : more);
      }
      await tap(archive);
    }

    Future<void> capture(String name) async {
      if (hold > 0) {
        debugPrint('YY_SCREEN_$name');
        await tester.pump(Duration(seconds: hold));
      }
    }

    client.main();
    await tester.pumpAndSettle();
    if (find.byTooltip('个人空间').evaluate().isNotEmpty) {
      await tap(find.byTooltip('个人空间'));
      await tap(find.text('退出此设备'));
      await tap(find.text('确认退出'));
    }
    expect(find.text('手机号登录'), findsOneWidget);
    await capture('PHONE');
    if (!returning) await tap(find.text('注册新账号'));
    await tester.enterText(find.byType(TextField).first, phone);
    await tester.enterText(find.byType(TextField).at(1), testPassword);
    if (!returning) {
      await tester.enterText(find.byType(TextField).at(2), testPassword);
      await tester.enterText(find.byType(TextField).last, nickname);
    }
    await tap(find.text(returning ? '登录' : '注册并登录'));
    expect(
      find.textContaining(returning ? '，$nickname' : '你好，$nickname'),
      findsOneWidget,
    );
    await tap(find.byTooltip('个人空间'));
    final id = tester.widget<SelectableText>(find.byType(SelectableText)).data!;
    expect(id, matches(r'^YY[0-9]{10}$'));
    debugPrint('YY_TEST_PROFILE=$id');
    await capture('PROFILE');
    await tap(find.byTooltip('返回首页'));
    const joinMode = String.fromEnvironment('YY_HOME_JOIN');
    if (joinMode.isNotEmpty) {
      await openArchive();
      await tap(find.text('绑定账号或沿用档案'));
      await tap(find.text('在另一个家沿用档案'));
      Future<void> accept(Finder action) async {
        await tap(action);
        await tap(find.text('取消'));
        await tap(action);
        for (final label in ['核对家庭和本人身份', '暂不建立亲属关系', '不共享内容或代管权']) {
          await tap(find.text(label));
        }
        await tap(find.text('确认'));
      }

      if (joinMode == 'account') {
        const target = String.fromEnvironment('YY_CHILD_ID');
        await tester.enterText(find.byType(TextField).last, target);
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tap(find.text('邀请孩子本人核对'));
        await tap(find.text('档案 1 · 小满'));
        expect(find.textContaining('本次未发送邀请'), findsOneWidget);
        await tap(find.text('返回'));
        await tap(find.text('邀请孩子本人核对'));
        await tap(find.text('已核对，家中还没有这个孩子'));
        for (final label in ['核对家庭和本人身份', '暂不建立亲属关系', '不共享内容或代管权']) {
          await tap(find.text(label));
        }
        await tap(find.text('确认'));
        expect(find.textContaining('待受邀人核对'), findsWidgets);
        return;
      }
      if (joinMode == 'manager') {
        await accept(find.textContaining('发起申请 ·'));
        expect(find.textContaining('0/2'), findsOneWidget);
      }
      if (joinMode == 'self') {
        await accept(find.text('本人确认加入'));
      } else {
        await accept(find.text('以监护人身份同意'));
      }
      expect(
        find.textContaining(joinMode == 'manager' ? '1/2' : '已加入家庭'),
        findsWidgets,
      );
      await tap(find.byType(BackButton));
      await tap(find.byType(BackButton));
      await tap(find.byTooltip('个人空间'));
      await tap(find.text('退出此设备'));
      await tap(find.text('确认退出'));
      return;
    }
    const inviteParent = bool.fromEnvironment('YY_INVITE_PARENT');
    const inviteJoint = bool.fromEnvironment('YY_INVITE_JOINT');
    const approveJoint = bool.fromEnvironment('YY_APPROVE_JOINT');
    if (inviteParent || inviteJoint || approveJoint) {
      await tap(find.text('家人').last);
      expect(find.text('3 位成员 · 2 个账号'), findsOneWidget);
      expect(find.text('豆豆'), findsOneWidget);
      await tap(find.text('豆豆'));
      if (inviteParent) {
        await tap(find.text('邀请另一位家长'));
        await capture('PARENTCHECK');
        await tap(find.text('发送亲子邀请'));
        await tap(find.byTooltip('刷新家庭名单'));
        expect(find.text('等待阿远确认亲子邀请'), findsOneWidget);
        await capture('PARENTINVITE');
      } else if (inviteJoint) {
        expect(find.text('阿远是爸爸'), findsOneWidget);
        await tap(find.text('邀请共同代管'));
        await capture('JOINTCHECK');
        await tap(find.text('发送代管邀请'));
        await tap(find.byTooltip('刷新家庭名单'));
        expect(find.text('等待阿远确认代管邀请'), findsOneWidget);
        await capture('JOINTINVITE');
      }
      if (approveJoint) {
        await tap(find.text('同意代管'));
        await capture('REVIEW');
        await tap(find.text('确认同意'));
        await tap(find.byTooltip('刷新家庭名单'));
        expect(find.text('同意代管'), findsNothing);
        expect(find.text('阿远是爸爸'), findsOneWidget);
      }
      await tap(find.byType(BackButton));
    }
    const elderIds = String.fromEnvironment('YY_ELDER_IDS');
    if (elderIds.isNotEmpty) {
      final targets = elderIds.split(',');
      expect(targets.toSet(), hasLength(4));
      expect(targets, hasLength(4));
      const titles = ['姥姥', '姥爷', '爷爷', '奶奶'];
      await tap(find.text('小家与邀请'));
      expect(find.text('豆豆'), findsOneWidget);
      expect(find.text('3 位成员 · 2 个账号'), findsOneWidget);
      for (var i = 0; i < 4; i++) {
        expect(targets[i], matches(r'^YY[0-9]{10}$'));
        if (find.text(targets[i]).evaluate().isNotEmpty) continue;
        await tap(find.text('邀请长辈'));
        await tap(find.text(titles[i]));
        await tester.enterText(find.byType(TextField), targets[i]);
        await tap(find.text('核对长辈身份'));
        expect(find.textContaining('以豆豆的${titles[i]}身份'), findsOneWidget);
        if (i == 0) await capture('ELDERCHECK');
        await tap(find.text('发送长辈邀请'));
        await tap(find.byTooltip('刷新邀请'));
        expect(find.text(targets[i]), findsOneWidget);
        expect(find.text('3 位成员 · 2 个账号'), findsOneWidget);
      }
      expect(find.text('撤回长辈邀请'), findsNWidgets(4));
      await tester.ensureVisible(find.text(targets.last));
      await tester.pumpAndSettle();
      await capture('ELDERS');
      await tap(find.byType(BackButton));
    }
    if (const bool.fromEnvironment('YY_CHECK_ELDER')) {
      await tap(find.text('小家与邀请'));
      expect(find.text('4 位成员 · 3 个账号'), findsOneWidget);
      expect(find.text('云姨'), findsOneWidget);
      expect(find.text('撤回长辈邀请'), findsNWidgets(3));
      expect(find.textContaining('云姨的长辈邀请 · 已加入'), findsOneWidget);
      await capture('FOUR');
      await tap(find.text('邀请长辈'));
      expect(find.text('邀请豆豆的哪位长辈？'), findsOneWidget);
      await capture('ELDERFORM');
      await tap(find.byType(BackButton));
      await tap(find.byType(BackButton));
    }
    if (const bool.fromEnvironment('YY_CHECK_SEVEN')) {
      await tap(find.text('小家与邀请'));
      await tap(find.byTooltip('刷新邀请'));
      final card = find.byType(FamilyCard);
      expect(card, findsOneWidget);
      Finder inFamily(String label) =>
          find.descendant(of: card, matching: find.text(label));
      expect(inFamily('7 位成员 · 6 个账号'), findsOneWidget);
      for (final name in ['小禾', '阿远', '云姨', '明叔', '林伯', '桂姨', '豆豆']) {
        expect(inFamily(name), findsOneWidget);
      }
      expect(inFamily('长辈'), findsNWidgets(4));
      expect(find.text('撤回长辈邀请'), findsNothing);
      await capture('SEVEN');
      await tester.ensureVisible(inFamily('豆豆'));
      await tester.pumpAndSettle();
      await capture('RELATIVES');
      await tap(find.byType(BackButton));
      await openArchive();
      expect(find.textContaining('小禾（我） · 主要代管'), findsOneWidget);
      expect(find.textContaining('阿远 · 共同代管'), findsOneWidget);
      for (final name in ['云姨', '明叔', '林伯', '桂姨']) {
        expect(find.textContaining(name), findsNothing);
      }
      await capture('PARENTS');
      await tap(find.byType(BackButton));
    }
    if (const bool.fromEnvironment('YY_CHECK_RELATIONS')) {
      await tap(find.text('小家与邀请'));
      await tap(find.text('家庭关系'));
      expect(find.byKey(const ValueKey('family-graph')), findsOneWidget);
      Finder relation(String name, String label) {
        final card = find.ancestor(
          of: find.text(name),
          matching: find.byWidgetPredicate(
            (w) =>
                w.key is ValueKey<String> &&
                (w.key! as ValueKey<String>).value.startsWith('relation-'),
          ),
        );
        return find.descendant(of: card, matching: find.text(label));
      }

      if (find.text('外婆').evaluate().isNotEmpty) {
        await tap(find.text('云姨'));
        await tester.enterText(find.byType(TextField), '');
        await tap(find.text('保存备注'));
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
      }
      expect(find.text('登录人 · 小禾'), findsOneWidget);
      expect(relation('小禾', '我'), findsOneWidget);
      expect(relation('云姨', '妈妈'), findsOneWidget);
      await capture('GRAPH');
      await tap(find.text('以小禾为中心'));
      await tap(find.text('选择阿远'));
      expect(relation('小禾', '伴侣'), findsOneWidget);
      expect(relation('云姨', '岳母'), findsOneWidget);
      await capture('PARTNER');
      await tap(find.text('以阿远为中心'));
      await tap(find.text('选择豆豆'));
      expect(relation('小禾', '妈妈'), findsOneWidget);
      expect(relation('云姨', '姥姥'), findsOneWidget);
      expect(find.text('登录人 · 小禾'), findsOneWidget);
      await capture('CENTER');
      await tap(find.text('成员列表'));
      expect(relation('云姨', '姥姥'), findsOneWidget);
      await tap(find.text('云姨'));
      await tester.enterText(find.byType(TextField), '外婆');
      await tap(find.text('保存备注'));
      await tap(find.byTooltip('刷新关系'));
      expect(relation('云姨', '外婆'), findsOneWidget);
      expect(relation('云姨', '称呼 · 姥姥'), findsOneWidget);
      expect(find.text('登录人 · 小禾'), findsOneWidget);
      await capture('LABEL');
      await tap(find.text('关系图'));
      expect(relation('云姨', '外婆'), findsOneWidget);
      await tap(find.byType(BackButton));
      expect(find.text('外婆'), findsNothing);
      await tap(find.text('家庭关系'));
      expect(relation('云姨', '外婆'), findsOneWidget);
      expect(relation('云姨', '称呼 · 妈妈'), findsOneWidget);
      await capture('REOPEN');
      await tap(find.byType(BackButton));
      await tap(find.byType(BackButton));
    }
    if (const bool.fromEnvironment('YY_INVITE_CARE')) {
      await openCare();
      if (find.textContaining('等待对方接受').evaluate().isEmpty &&
          find.textContaining('照护中').evaluate().isEmpty) {
        await tap(find.text('为豆豆安排照护'));
        await tap(find.text('云姨 · 姥姥'));
        expect(find.textContaining('接收人 ID · YY'), findsOneWidget);
        await tap(find.text('查看和代记'));
        await tap(find.text('2 小时'));
        await capture('CAREPLAN');
        await tap(find.text('预览照护范围'));
        expect(find.textContaining('豆豆的睡眠'), findsOneWidget);
        await capture('CARECHECK');
        await tap(find.text('发送照护邀请'));
      }
      await tap(find.byTooltip('刷新照护权限'));
      expect(find.textContaining('豆豆 · 睡眠 · 查看和代记'), findsOneWidget);
      if (find.textContaining('等待对方接受').evaluate().isNotEmpty) {
        expect(find.text('查看照护示例'), findsNothing);
        await capture('CAREWAIT');
      }
      if (const bool.fromEnvironment('YY_WAIT_CARE')) {
        final deadline = DateTime.now().add(const Duration(minutes: 4));
        while (find.textContaining('记录人 · 云姨').evaluate().isEmpty &&
            DateTime.now().isBefore(deadline)) {
          await tester.pump(const Duration(seconds: 6));
          await tap(find.byTooltip('刷新照护权限'));
          if (find.text('查看照护示例').evaluate().isNotEmpty) {
            await tap(find.text('查看照护示例'));
          }
        }
        expect(find.textContaining('豆豆 · 午睡（模拟）'), findsOneWidget);
        expect(find.textContaining('记录人 · 云姨'), findsOneWidget);
        expect(find.text('代记一次午睡'), findsNothing);
        await capture('CARERESULT');
      }
      await tap(find.byType(BackButton));
    }
    if (const bool.fromEnvironment('YY_STOP_CARE')) {
      await openCare();
      if (find.textContaining('已撤销').evaluate().isEmpty) {
        expect(find.textContaining('云姨 · 姥姥'), findsOneWidget);
        expect(find.textContaining('豆豆 · 睡眠 · 查看和代记'), findsOneWidget);
        await tap(find.text('查看照护示例'));
        expect(find.textContaining('记录人 · 云姨'), findsOneWidget);
        await tap(find.text('撤销照护'));
        await tap(find.text('取消'));
        expect(find.textContaining('记录人 · 云姨'), findsOneWidget);
        await tap(find.text('撤销照护'));
        await capture('REVOCATION');
        await tap(find.text('确认撤销'));
      }
      await tap(find.byTooltip('刷新照护权限'));
      expect(find.textContaining('已撤销'), findsOneWidget);
      expect(find.textContaining('撤销时间'), findsOneWidget);
      expect(find.text('查看照护示例'), findsNothing);
      await capture('REVOKED');
      await tap(find.byType(BackButton));
      await tap(find.byTooltip('刷新邀请'));
      expect(find.text('7 位成员 · 6 个账号'), findsOneWidget);
      await tap(find.text('家庭关系'));
      expect(find.text('云姨'), findsOneWidget);
      expect(find.text('外婆'), findsOneWidget);
      await capture('UNCHANGED');
      await tap(find.byType(BackButton));
      await tap(find.byType(BackButton));
    }
    const soloId = String.fromEnvironment('YY_SOLO_PARENT');
    if (soloId.isNotEmpty) {
      expect(soloId, matches(r'^YY[0-9]{10}$'));
      await tap(find.text('家人'));
      await tap(find.text('邀请'));
      await tap(find.text('亲子邀请'));
      if (find.text('为孩子建家').evaluate().isNotEmpty) {
        await tap(find.text('为孩子建家'));
        await tap(find.text('暂不建档'));
        await tap(find.text('为孩子建家'));
        await tester.enterText(find.byType(TextField), '小满');
        await tap(find.text('妈妈'));
        expect(find.text('同时邀请另一位家长'), findsNothing);
        await tap(find.text('下一步'));
        expect(find.text('确认添加孩子'), findsOneWidget);
        await capture('SOLOPREVIEW');
        await tap(find.text('我已获得监护人同意，为孩子建立档案'));
        await tap(find.text('确认添加'));
      }
      await tap(find.text('查看我的小家'));
      expect(find.text('小满'), findsOneWidget);
      expect(find.text('伴侣'), findsNothing);
      if (find.text('邀请另一位家长').evaluate().isNotEmpty) {
        expect(find.text('2 位成员 · 1 个账号'), findsOneWidget);
        await capture('SOLOHOME');
        await tap(find.text('邀请另一位家长'));
        await tester.enterText(find.byType(TextField).last, soloId);
        await tap(find.text('核对家长'));
        expect(find.textContaining('阿江'), findsOneWidget);
        await capture('SOLOINVITE');
        await tap(find.text('发送亲子邀请'));
      }
      if (find.text('等待阿江确认亲子邀请').evaluate().isNotEmpty) {
        await capture('SOLOWAIT');
        final deadline = DateTime.now().add(const Duration(minutes: 4));
        while (find.text('阿江是爸爸').evaluate().isEmpty &&
            DateTime.now().isBefore(deadline)) {
          await tester.pump(const Duration(seconds: 5));
          await tap(find.byTooltip('刷新邀请'));
        }
      }
      expect(find.text('阿江是爸爸'), findsOneWidget);
      expect(find.text('3 位成员 · 2 个账号'), findsOneWidget);
      expect(find.text('伴侣'), findsNothing);
      expect(find.byType(FamilyCard), findsOneWidget);
      await capture('SOLOTHREE');
      await tap(find.text('家庭关系'));
      expect(find.text('伴侣'), findsNothing);
      await capture('SOLOTREE');
      await tap(find.byType(BackButton));
      await tap(find.byType(BackButton));
      await tap(find.byType(BackButton));
      await openArchive();
      expect(find.text('小满'), findsOneWidget);
      expect(find.textContaining('知夏（我） · 主要代管'), findsOneWidget);
      expect(find.textContaining('阿江'), findsNothing);
      await tap(find.byType(BackButton));
    }
    if (const bool.fromEnvironment('YY_CHECK_PROFILES')) {
      const twinsHold = int.fromEnvironment('YY_TWIN_HOLD');
      await tap(find.text('家人'));
      Future<void> create({required bool twin}) async {
        await tap(find.text('家庭管理'));
        await tap(find.text('添加孩子'));
        if (twin) {
          await tap(find.text('添加另一个孩子'));
          expect(find.textContaining('双胞胎'), findsWidgets);
          await capture('TWINCHECK');
          await tap(find.text('为另一个孩子建档'));
        }
        await tester.enterText(find.byType(TextField), 'AnAn');
        await tap(find.text('妈妈'));
        await tap(find.text('下一步'));
        await tap(find.text('我已获得监护人同意，为孩子建立档案'));
        await tap(find.text('确认添加'));
        await tap(find.byType(BackButton));
      }

      if (find.text('AnAn').evaluate().isEmpty) {
        await create(twin: false);
      }
      if (find.text('AnAn').evaluate().length == 1) {
        expect(find.text('3 位成员 · 2 个账号'), findsOneWidget);
        await capture('FIRSTSAVED');
        if (twinsHold > 0) {
          await tester.pump(const Duration(seconds: twinsHold));
        }
        await create(twin: true);
      }
      expect(find.text('AnAn'), findsNWidgets(2));
      expect(find.text('4 位成员 · 2 个账号'), findsOneWidget);
      await capture('TWINSAVED');
      await tap(find.text('家庭管理'));
      await tap(find.text('添加孩子'));
      await tap(find.text('核对两份档案'));
      expect(find.textContaining('暂停合并'), findsOneWidget);
      expect(find.textContaining('生日相同'), findsOneWidget);
      expect(find.text('建档人 · $nickname'), findsNWidgets(2));
      await capture('SOURCES');
      await tap(find.text('取消核对'));
      await tap(find.text('沿用档案 2'));
      await capture('REVIEWTWO');
      await tap(find.text('确认沿用'));
      expect(
        find.descendant(
          of: find.ancestor(
            of: find.text('档案 2'),
            matching: find.byType(ListTile),
          ),
          matching: find.byIcon(Icons.expand_less_rounded),
        ),
        findsOneWidget,
      );
      expect(find.text('AnAn'), findsNWidgets(2));
      await capture('EXACTTWIN');
      await tap(find.byType(BackButton));
    }
    if (const bool.fromEnvironment('YY_LINK_ELDER')) {
      await tap(find.text('家人').last);
      await tap(find.byTooltip('刷新邀请'));
      final counts = find.text('5 位成员 · 3 个账号');
      final ties = find.textContaining('安姨 · 姥姥 · 邀请尾号');
      final pending = find.text('撤回长辈邀请');
      Future<void> children() async {
        expect(counts, findsOneWidget);
        await tap(find.text('家庭管理'));
        final rows = find.descendant(
          of: find.byType(FamilyChildren),
          matching: find.text('AnAn'),
        );
        expect(rows, findsNWidgets(2));
        await tap(rows.first);
        await tap(rows.last);
      }

      final sent = pending.evaluate().isNotEmpty;
      await children();
      if (ties.evaluate().length == 1) {
        if (!sent) {
          await tap(find.text('邀请长辈').last);
          expect(find.textContaining('档案 2'), findsWidgets);
          await capture('ALREADY');
          await tap(find.text('选择安姨'));
          await tap(find.text('姥姥'));
          await tap(find.text('核对长辈身份'));
          expect(find.textContaining('不沿用其他孩子的照护权限'), findsOneWidget);
          await tester.ensureVisible(find.text('发送长辈邀请'));
          await tester.pumpAndSettle();
          await capture('NEWCHECK');
          await tap(find.text('发送长辈邀请'));
        }
        expect(ties, findsOneWidget);
        await tap(find.byType(BackButton));
        await tap(find.byTooltip('刷新邀请'));
        expect(find.textContaining('档案 2 · 邀请尾号'), findsOneWidget);
        await tester.ensureVisible(pending);
        await tester.pumpAndSettle();
        await capture('WAITAN');
        final deadline = DateTime.now().add(const Duration(minutes: 4));
        while (pending.evaluate().isNotEmpty &&
            DateTime.now().isBefore(deadline)) {
          await tester.pump(const Duration(seconds: 5));
          await tap(find.byTooltip('刷新邀请'));
        }
        expect(pending, findsNothing);
        await children();
      }
      expect(ties, findsNWidgets(2));
      final tails = tester
          .widgetList<Text>(ties)
          .map((label) => label.data!.split(' ').last)
          .toList();
      expect(tails.toSet(), hasLength(2));
      await tester.ensureVisible(ties.last);
      await tester.pumpAndSettle();
      await capture('BOTHKIDS');
      await tap(find.byType(BackButton));
      await openCare();
      expect(find.text('为AnAn安排照护'), findsNWidgets(2));
      expect(find.textContaining('照护中'), findsOneWidget);
      expect(find.textContaining(tails.first), findsOneWidget);
      expect(find.textContaining(tails.last), findsNothing);
      await capture('CARESINGLE');
      await tap(find.text('为AnAn安排照护').last);
      expect(find.text('我们的小家 · 档案 2'), findsOneWidget);
      await tap(find.text('安姨 · 姥姥'));
      await tap(find.text('预览照护范围'));
      expect(find.textContaining(tails.last), findsOneWidget);
      expect(find.textContaining(tails.first), findsNothing);
      await capture('NEWPREVIEW');
      await tap(find.byType(BackButton));
      await tap(find.byTooltip('刷新照护权限'));
      expect(find.textContaining('等待对方接受'), findsNothing);
      expect(find.textContaining('照护中'), findsOneWidget);
      await tap(find.byType(BackButton));
    }
    if (const bool.fromEnvironment('YY_REVIEW_RESUME')) {
      await openArchive();
      expect(find.text('你可以确认重大变更'), findsOneWidget);
      await tap(find.text('授权与复核'));
      await tap(find.text('监护资格存疑'));
      expect(find.text('确认申请复核'), findsOneWidget);
      // 在模拟器将应用切到后台，暂停这个样本的唯一资格后返回。
      debugPrint('YY_SCREEN_REVIEWDIALOG');
      for (var i = 0; i < 90; i++) {
        await tester.pump(const Duration(seconds: 1));
        if (find.text('确认申请复核').evaluate().isEmpty &&
            find.text('暂无可查看的共同代管授权。').evaluate().isNotEmpty) {
          break;
        }
      }
      await tester.pumpAndSettle();
      expect(find.text('确认申请复核'), findsNothing);
      expect(find.textContaining('豆豆'), findsNothing);
      expect(find.text('暂无可查看的共同代管授权。'), findsOneWidget);
      await capture('REVIEWCLEARED');
      await tap(find.byType(BackButton));
      expect(find.text('暂无可查看的孩子档案'), findsOneWidget);
      await tap(find.byType(BackButton));
    }
    if (const bool.fromEnvironment('YY_WITHDRAW_JOINT')) {
      await openArchive();
      await tap(find.text('授权与复核'));
      expect(find.textContaining('授权尾号'), findsOneWidget);
      await tap(find.text('申请撤回'));
      await tap(find.text('取消'));
      await tap(find.text('申请撤回'));
      await tap(find.text('确认申请撤回'));
      expect(find.textContaining('等待人工复核'), findsOneWidget);
      await tap(find.byTooltip('刷新授权与复核'));
      expect(find.text('复核中暂停的共同代管'), findsOneWidget);
      expect(find.text('申请撤回'), findsNothing);
      expect(find.textContaining('原授权尾号'), findsOneWidget);
      await tap(find.byType(BackButton));
      await tap(find.byType(BackButton));
    }
    if (const bool.fromEnvironment('YY_CHECK_APPEAL')) {
      await openArchive();
      await tap(find.text('授权与复核'));
      expect(find.text('小苗 · 云枫'), findsOneWidget);
      expect(find.textContaining('授权尾号'), findsOneWidget);
      expect(find.text('豆豆 · 云枫'), findsOneWidget);
      expect(find.textContaining('已申诉'), findsOneWidget);
      await tap(find.text('查看处理记录'));
      expect(find.textContaining('已补正'), findsOneWidget);
      await capture('AFTERRESTART');
      await tap(find.byType(BackButton));
      await tap(find.byType(BackButton));
    }
    if (const bool.fromEnvironment('YY_REVIEW_FLOW')) {
      Future<void> waitStage(String text) async {
        for (var i = 0; i < 60; i++) {
          if (find.textContaining(text).evaluate().isNotEmpty) return;
          await tester.pump(const Duration(seconds: 2));
          await tap(find.byTooltip('刷新授权与复核'));
        }
        fail('未收到模拟复核结果。');
      }

      await openArchive();
      await tap(find.text('授权与复核'));
      expect(find.text('小苗 · 云枫'), findsOneWidget);
      expect(find.text('豆豆 · 云枫'), findsOneWidget);
      await capture('TWOCHILDREN');
      await tap(find.text('联系不上必要参与人'));
      await tap(find.text('取消'));
      expect(find.text('联系不上必要参与人'), findsOneWidget);
      await tap(find.text('联系不上必要参与人'));
      await tap(find.text('确认申请复核'));
      expect(find.textContaining('等待人工复核'), findsOneWidget);
      await capture('UNDERREVIEW');
      await waitStage('待补正');
      await tap(find.text('补正资料'));
      await tap(find.text('确认模拟补正'));
      expect(find.textContaining('已补正'), findsOneWidget);
      await capture('SUPPLEMENTED');
      await waitStage('复核未通过');
      await tap(find.text('发起申诉'));
      await tap(find.text('确认申诉'));
      expect(find.textContaining('已申诉'), findsOneWidget);
      await tap(find.text('查看处理记录'));
      expect(find.textContaining('已补正'), findsOneWidget);
      expect(find.text('小苗 · 云枫'), findsOneWidget);
      await capture('APPEALED');
      await tap(find.byType(BackButton));
      await tap(find.text('重大变更'));
      expect(find.text('暂无待确认的重大变更。'), findsOneWidget);
      await tap(find.byType(BackButton));
      await tap(find.byType(BackButton));
    }
    if (const bool.fromEnvironment('YY_GUARDIANS')) {
      Future<void> waitFor(Finder finder) async {
        final deadline = DateTime.now().add(const Duration(minutes: 4));
        while (finder.evaluate().isEmpty && DateTime.now().isBefore(deadline)) {
          await tester.pump(const Duration(seconds: 5));
          await tap(find.byTooltip('刷新重大变更'));
        }
        expect(finder, findsOneWidget);
      }

      await tap(find.text('小家与邀请'));
      await tap(find.byTooltip('刷新邀请'));
      expect(find.text('3 位成员 · 2 个账号'), findsOneWidget);
      expect(find.text('小满'), findsOneWidget);
      expect(find.text('阿江是爸爸'), findsOneWidget);
      if (find.text('邀请共同代管').evaluate().isNotEmpty) {
        await tap(find.text('邀请共同代管'));
        await tap(find.text('发送代管邀请'));
        await tap(find.byTooltip('刷新邀请'));
      }
      expect(find.text('撤回代管邀请'), findsOneWidget);
      await tap(find.byType(BackButton));
      await openArchive();
      expect(find.textContaining('阿江 · 共同代管'), findsNothing);
      await tap(find.text('重大变更'));
      if (find.textContaining('0 / 2').evaluate().isNotEmpty) {
        expect(find.text('阿江 · 待确认'), findsOneWidget);
        await capture('NOVOTES');
        await tap(find.text('我同意'));
        await tap(find.text('取消'));
        expect(find.textContaining('0 / 2'), findsOneWidget);
        await tap(find.text('我同意'));
        await tap(find.text('确认同意'));
      }
      expect(find.textContaining('1 / 2'), findsOneWidget);
      expect(find.text('我同意'), findsNothing);
      await capture('ONEVOTE');
      await waitFor(find.text('受邀人已接受'));
      expect(find.text('阿江 · 待确认'), findsOneWidget);
      expect(find.textContaining('1 / 2'), findsOneWidget);
      await tap(find.byType(BackButton));
      await tap(find.byTooltip('刷新孩子档案'));
      expect(find.textContaining('阿江 · 共同代管'), findsNothing);
      await capture('STILLONE');
      await tap(find.text('重大变更'));
      expect(find.text('受邀人已接受'), findsOneWidget);
      await capture('BOTHSTEPS');
      await waitFor(find.text('暂无待确认的重大变更。'));
      await tap(find.byType(BackButton));
      await tap(find.byTooltip('刷新孩子档案'));
      expect(find.textContaining('阿江 · 共同代管'), findsOneWidget);
      expect(find.textContaining('知夏（我） · 主要代管'), findsOneWidget);
      await capture('JOINTDONE');
      await tap(find.byType(BackButton));
    }
    if (addChild) {
      await tap(find.text('家人'));
      expect(find.text('2 位家人'), findsOneWidget);
      expect(find.text('添加孩子'), findsNothing);
      await tap(find.text('家庭管理'));
      await tap(find.text('添加孩子'));
      await tester.enterText(find.byType(TextField), '豆豆');
      await tap(find.text('妈妈'));
      await tap(find.text('下一步'));
      expect(find.textContaining('主要代管人'), findsOneWidget);
      await capture('PREVIEW');
      await tap(find.text('我已获得监护人同意，为孩子建立档案'));
      await tap(find.text('确认添加'));
      await tap(find.byType(BackButton));
      expect(find.text('3 位成员 · 2 个账号'), findsOneWidget);
      await tap(find.byTooltip('刷新邀请'));
      expect(find.text('豆豆'), findsOneWidget);
      await capture('THREE');
      await openArchive();
      expect(find.text('豆豆'), findsOneWidget);
      expect(find.textContaining('主要代管'), findsOneWidget);
      expect(find.text('重大变更需由监护人确认'), findsOneWidget);
      await capture('MANAGER');
      await tap(find.byType(BackButton));
    }
    if (checkRoles) {
      await openArchive();
      expect(find.text('豆豆'), findsOneWidget);
      expect(find.text('暖暖'), findsOneWidget);
      expect(find.text('有效监护人'), findsNWidgets(2));
      expect(find.text('日常代管人'), findsNWidgets(2));
      expect(find.text('你可以确认重大变更'), findsOneWidget);
      expect(find.text('重大变更需由监护人确认'), findsOneWidget);
      await capture('ROLES');
      await tap(find.byTooltip('刷新孩子档案'));
      expect(find.text('豆豆'), findsOneWidget);
      await tap(find.byType(BackButton));
    }
    if (checkWithdrawn) {
      await tap(find.text('小家与邀请'));
      await tap(find.byTooltip('刷新邀请'));
      expect(find.text('已撤回'), findsWidgets);
      expect(find.text('已拒绝'), findsOneWidget);
      expect(find.text('我们的小家'), findsNothing);
      expect(find.textContaining('等待'), findsNothing);
      await capture('RESOLVED');
      await tap(find.byType(BackButton));
    }
    if (familyPartner.isNotEmpty) {
      expect(familyPartner, matches(r'^YY[0-9]{10}$'));
      await tap(find.text('小家与邀请'));
      expect(find.text('我们的小家'), findsOneWidget);
      expect(find.text('2 位成员 · 已确认伴侣关系'), findsOneWidget);
      expect(find.text('我'), findsOneWidget);
      expect(find.text('伴侣'), findsOneWidget);
      expect(find.text(familyPartner), findsOneWidget);
      expect(find.text(id), findsOneWidget);
      expect(find.text('等待对方确认'), findsNothing);
      await capture('FAMILY');
      await tap(find.byTooltip('刷新邀请'));
      expect(find.text(familyPartner), findsOneWidget);
      await tap(find.byType(BackButton));
    }
    if (partnerId.isNotEmpty) {
      expect(partnerId, matches(r'^YY[0-9]{10}$'));
      await tap(find.text('小家与邀请'));
      await tester.enterText(find.byType(TextField), partnerId);
      await tap(find.text('核对身份'));
      expect(find.text(partnerId), findsOneWidget);
      expect(find.textContaining('新建一个小家'), findsOneWidget);
      await capture('CHECK');
      await tap(find.text('确认发送'));
      expect(find.text('等待对方确认'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await capture('SENT');
      await tap(find.byTooltip('刷新邀请'));
      expect(find.text(partnerId), findsOneWidget);
      expect(find.text('等待对方确认'), findsOneWidget);
      if (withdrawAndResend) {
        await tap(find.text('撤回邀请'));
        await tap(find.text('取消'));
        expect(find.text('等待对方确认'), findsOneWidget);
        await tap(find.text('撤回邀请'));
        await tap(find.text('确认撤回'));
        await tap(find.byTooltip('刷新邀请'));
        expect(find.text('已撤回'), findsOneWidget);
        expect(find.text('等待对方确认'), findsNothing);
        await capture('WITHDRAWN');
        await tester.enterText(find.byType(TextField), partnerId);
        await tap(find.text('核对身份'));
        await tap(find.text('确认发送'));
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        await tap(find.byTooltip('刷新邀请'));
        expect(find.text('等待对方确认'), findsOneWidget);
        expect(find.text('已撤回'), findsOneWidget);
        await capture('RESENT');
      }
      await tap(find.byType(BackButton));
    }

    Future<void> reopen() async {
      await tester.pumpWidget(const SizedBox.shrink());
      client.main();
      await tester.pumpAndSettle();
    }

    await reopen();
    expect(find.textContaining('，$nickname'), findsOneWidget);
    await tap(find.byTooltip('个人空间'));
    expect(find.text(id), findsOneWidget);
    await tap(find.text('退出此设备'));
    await tap(find.text('确认退出'));
    expect(find.text('手机号登录'), findsOneWidget);
    await reopen();
    expect(find.text('手机号登录'), findsOneWidget);
  });
}

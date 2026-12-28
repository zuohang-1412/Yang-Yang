import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'accounts.dart';

import 'package:uuid/uuid.dart';

class _Link extends Transport {
  bool offline = false;

  bool delay = false;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) {
      throw const ApiFailure('network');
    }
    final result = await super.send(method, path, body: body, token: token);
    if (delay && path.endsWith('/parent-assistance')) {
      await Future<void>.delayed(const Duration(seconds: 5));
    }
    return result;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('小禾只邀成年豆豆一次，结束后不再提醒', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);

    const fixture = int.fromEnvironment('YY_FIXTURE');
    expect(fixture, inInclusiveRange(1000, 9999));

    final link = _Link();
    addTearDown(link.close);
    final api = ApiClient(link);
    Future<void> hit(String label) async {
      debugPrint('点击 $label');
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle(
        const Duration(milliseconds: 50),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );

      final f = find.text(label);
      for (var i = 0; i < 240 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 50));
      }
      expect(f, findsWidgets, reason: label);
      await Scrollable.ensureVisible(t.element(f.last), alignment: 0.5);
      await t.pumpAndSettle(
        const Duration(milliseconds: 50),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
      await t.tap(f.last);
      await t.pumpAndSettle(
        const Duration(milliseconds: 50),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
    }

    Future<void> see(String text) async {
      for (
        var i = 0;
        i < 200 && find.textContaining(text).evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 50));
      }
      expect(find.textContaining(text), findsWidgets, reason: text);
    }

    FlutterSecureStorage store(String name) => FlutterSecureStorage(
      aOptions: AndroidOptions(storageNamespace: name),
      iOptions: IOSOptions(
        accountName: name,
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );

    final vault = store('newHome$fixture');

    final originalParent = store('originalParent$fixture');

    final fatherStore = store('originalFather$fixture');
    final father = IdentityRepository(api, fatherStore);
    final parent = IdentityRepository(api, originalParent);
    final me = IdentityRepository(api, vault);

    Future<String> token(FlutterSecureStorage v) async =>
        (await v.read(key: IdentityRepository.sessionKey))!;
    const cold = bool.fromEnvironment('READ_BACK');
    Future<void> mount(IdentityRepository user) async {
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
      await t.pumpWidget(
        ProviderScope(
          overrides: [identityProvider.overrideWithValue(user)],
          child: const YangYangApp(),
        ),
      );
      await hit('家人');
    }

    if (!cold) {
      final mom = await testAccount(parent, '139000${fixture}3', '小禾');
      final kid = await testAccount(me, '139000${fixture}1', '豆豆');

      await link.send(
        'POST',
        '/new-home/$fixture',
        body: {
          'id': kid.profile.yangyangId,
          'parent': mom.profile.yangyangId,

          'father': (await testAccount(
            father,
            '139000${fixture}4',
            '阿远',
          )).profile.yangyangId,
        },
      );
    }
    final family = (await api.localFamilies(await token(vault)))
        .items
        .single
        .familyId;
    Future<AssistanceBoard> board([
      String op = 'list',
      String ref = '',
    ]) async => api.parentAssistance(
      AssistanceRequest(family: family, action: op, ref: ref),
      await token(originalParent),
    );
    Future<void> page(IdentityRepository who) async {
      await mount(who);
      await hit('协助父母');
    }

    Future<void> invite(String kind) async {
      await page(parent);
      await see('邀请成年子女');
      await hit(
        '豆豆 · ${(await board()).children.single.name.split(' · ').last}',
      );
      if (kind != '复诊') await hit(kind);
      await hit('预览邀请');
      expect((await board()).items, isEmpty);
      await hit('修改邀请');
      await hit('30 分钟');
      await hit('预览邀请');
      await hit('确认邀请一次');
      await see('待确认');
    }

    Future<void> reminder(bool assistant) async {
      await mount(me);
      await hit('首页');
      if (assistant) {
        await hit('我的助手');
      } else {
        final bell = find.byTooltip('提醒与免打扰');
        await t.pumpAndSettle();
        await t.tap(bell.last);
        await t.pumpAndSettle();
      }
      await hit('协助提醒');
    }

    if (!cold) {
      final parentId = (await api.localFamilies(await token(originalParent)))
          .items
          .single;
      expect(parentId.familyId, family);
      final auth = await token(originalParent);
      final home = (await api.readCalendar(
        const CalendarSearch(query: ''),
        auth,
      )).items.single;
      final start =
          (DateTime.now().millisecondsSinceEpoch ~/ 60000 + 60) * 60000;
      await api.saveCalendar(
        CalendarEdit(
          owner: home.selfRef,
          revision: home.revision,
          books: '私密日历',
          events: [
            Appointment(
              key: 'weekly',
              book: '私密日历',
              title: '虚构检查报告',
              place: '虚构诊室',
              start: start,
              end: start + 3600000,
              day: false,
              first: 0,
              second: 0,
              guests: [],
            ),
          ],
          windows: [],
        ),
        auth,
      );
      await page(parent);
      await hit((await board()).children.single.name);
      await hit('请助手从本人日历取时');
      await hit('采用此时段');
      await hit('预览邀请');
      expect(find.textContaining('虚构'), findsNothing);
      await hit('取消草稿');
      expect((await board()).items, isEmpty);
      await hit((await board()).children.single.name);
      await hit('请助手从本人日历取时');
      await hit('采用此时段');
      await hit('预览邀请');
      await hit('确认邀请一次');
      await see('待确认');
      expect((await board()).items.single.start, start ~/ 1000);
      await hit('撤回邀请');
      await see('暂无协助安排');
      await invite('复诊');
      await page(father);
      await see('暂无协助安排');
      expect(find.textContaining('门诊大厅'), findsNothing);
      await page(me);
      await see('复诊 · 门诊大厅');
      await hit('接受协助邀请');
      await see('协助中');
      final parentIdNumber = (await board()).items.single;
      expect(parentIdNumber.kind, '复诊');
      await reminder(true);
      await see('复诊 · 门诊大厅');
      link.offline = true;
      await see('暂时无法核对');
      expect(find.textContaining('门诊大厅'), findsNothing);
      link.offline = false;
      await see('复诊 · 门诊大厅');
      await reminder(false);
      await see('复诊 · 门诊大厅');
      await page(parent);
      await hit('停止协助');
      await see('暂无协助安排');
      await reminder(true);
      await see('暂无协助安排');
      await invite('采购');
      await page(me);
      await see('采购 · 超市入口');
      await hit('拒绝');
      await see('暂无协助安排');
      await invite('陪伴');
      await hit('撤回邀请');
      await see('暂无协助安排');
      await invite('陪伴');
      await page(me);
      await hit('接受协助邀请');
      await see('协助中');
      await reminder(false);
      await see('陪伴 · 小区门口');
      final ref = (await board()).items.single.ref;
      link.delay = true;
      await t.pump(const Duration(seconds: 3));
      link.delay = false;
      await board('stop', ref);
      await see('暂无协助安排');
      await t.pump(const Duration(seconds: 3));
      expect(find.textContaining('小区门口'), findsNothing);
      final current = await board();
      final id = const Uuid().v4();
      await api.parentAssistance(
        AssistanceRequest(
          family: family,
          action: 'invite',
          ref: id,
          recipient: current.children.single.ref,
          kind: '采购',
          place: '家中',
          start: current.now,
          end: current.now + 12,
        ),
        await token(originalParent),
      );
      await api.parentAssistance(
        AssistanceRequest(family: family, action: 'accept', ref: id),
        await token(vault),
      );
      await see('采购 · 家中');
      await t.pump(const Duration(seconds: 9));
      await see('暂无协助安排');
      expect(find.textContaining('采购 · 家中'), findsNothing);
    }
    await page(me);
    await see('暂无协助安排');
    await page(parent);
    await see('邀请成年子女');
    expect((await board()).items, isEmpty);
    await mount(parent);
    await hit('家庭管理');
    await see('小禾是妈妈');
  });
}

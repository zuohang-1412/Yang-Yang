import 'accounts.dart';

import 'package:crypto/crypto.dart';

import 'package:uuid/uuid.dart';

import 'package:yangyang/api/client.g.dart' hide Archive;
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Link extends Transport {
  int attempts = 0;
  bool loseBowel = false;
  bool loseEnd = false, offline = false, loseStart = false;
  List<FeedEntry> history = [];

  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (RegExp(
      '星云虚构片|月牙虚构片|洗澡|散步|reading|feeding|preparing|pregnant|备孕|孕期|经期|2024-02|2024-03|胎动|宫缩|movement|contraction|2023-12',
    ).hasMatch('$path $body')) {
      fail('意外外发个人选择');
    }
    if (path.endsWith('/bowel-record')) attempts++;
    if (offline) throw const ApiFailure('network');

    final response = await super.send(method, path, body: body, token: token);
    if (loseBowel && path.endsWith('/bowel-record')) {
      loseBowel = false;
      throw const ApiFailure('network');
    }
    if (loseEnd && path.endsWith('/sleep-end')) {
      loseEnd = false;
      throw const ApiFailure('network');
    }
    if (loseStart && path.endsWith('/sleep-start')) {
      loseStart = false;
      throw const ApiFailure('network');
    }
    if (path.endsWith('/feed-history')) {
      history = FeedHistory.fromJson(response).items;
    }
    return response;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('孩子首页', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = _Link();
    addTearDown(link.close);
    const medication = bool.fromEnvironment("MEDICATION");
    const bowel = medication || bool.fromEnvironment("BOWEL");
    const restore = bool.fromEnvironment('RESTORE');
    const custom = bool.fromEnvironment('CUSTOM');
    final c = ProviderContainer(
      overrides: [
        identityProvider.overrideWithValue(
          IdentityRepository(
            ApiClient(link),
            vault,
            sleepClock: () =>
                DateTime.now().subtract(Duration(days: restore ? 0 : 1)),
            eventClock: () => restore
                ? DateTime(2027, 1, 1, 0, 1)
                : DateTime(2026, 12, 31, 23, 59),
          ),
        ),
      ],
    );
    addTearDown(c.dispose);
    final repo = c.read(identityProvider);
    Future<void> hit(String label) async {
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
      await t.pump(const Duration(milliseconds: 400));
      final f = find.text(label);
      for (var i = 0; i < 60 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(f, findsWidgets, reason: label);
      await Scrollable.ensureVisible(t.element(f.last), alignment: 0.5);
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
      await t.tap(f.last);
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
    }

    Future<void> see(String text) async {
      for (
        var i = 0;
        i < 100 && find.textContaining(text).evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.textContaining(text), findsWidgets, reason: text);
    }

    const common = bool.fromEnvironment('COMMON');
    Future<void> launch() async {
      await t.pumpWidget(
        UncontrolledProviderScope(container: c, child: const YangYangApp()),
      );
      await see('按人选择首页');
    }

    Future<void> visit() async {
      for (final pair in [('心情', '私人日记'), ('纪念日', '纪念日历')]) {
        await hit(pair.$1);
        await see(pair.$2);
        if (pair.$1 == "心情") await see("仅自己可见，保存后");
        await Navigator.of(t.element(find.text(pair.$2).last)).maybePop();
        await t.pumpAndSettle();
      }
    }

    const phone = String.fromEnvironment('PHONE');
    const marker = 'home-choice-session-check';
    if (!restore) {
      final account = await testAccount(repo, phone, '小禾');
      const partner = String.fromEnvironment('PARTNER');
      if (partner.isNotEmpty) {
        expect(common, isTrue);
        final api = ApiClient(link);
        final peer = await testSession(api, partner, '阿远');
        final invite = await api.invitePartner(
          PartnerRequest(
            yangyangId: account.profile.yangyangId,
            requestId: const Uuid().v4(),
            intent: 'new_family',
          ),
          peer.token,
        );
        final family = await repo.authenticated(
          (api, t) => api.acceptPartner(
            InvitationAction(invitationId: invite.invitationId),
            t,
          ),
        );
        expect(family.members, hasLength(2));
        expect(family.children, isEmpty);
        expect(
          (await api.myFamilies(peer.token)).items.single.familyId,
          family.familyId,
        );
      }
      if (common) {
        await launch();
        await hit('调整常用入口');
        await hit('显示心情');
        await hit('显示纪念日');
        await hit('完成调整');
        await visit();
        if (partner.isNotEmpty) {
          await t.pumpWidget(const SizedBox.shrink());
          await repo.signOut();
          await repo.login(partner, testPassword);
          await launch();
          await see('调整常用入口');
          expect(find.text('心情'), findsNothing);
          expect(find.text('纪念日'), findsNothing);
          await hit('调整常用入口');
          for (final name in ['显示心情', '显示纪念日']) {
            expect(
              t
                  .widget<FilterChip>(find.widgetWithText(FilterChip, name))
                  .selected,
              isFalse,
            );
          }
          return;
        }
      }
      await repo.authenticated((api, token) async {
        for (var i = 0; i < 90; i++) {
          final kids = (await api.managedChildren(token)).items;
          if (kids.length == 2) return;
          try {
            if (kids.isEmpty) {
              final consent = await api.checkSoloChild(token);
              await api.registerSoloChild(
                SoloChildRequest(
                  consentId: consent.consentId,
                  requestId: const Uuid().v4(),
                  nickname: '豆豆',
                  parentRole: 'mother',
                ),
                token,
              );
            } else {
              final kid = kids.single;
              final consent = await api.checkChildRegistration(
                RosterCheck(
                  familyId: kid.familyId,
                  rosterVersion: kid.rosterVersion,
                ),
                token,
              );
              await api.registerChild(
                ChildRequest(
                  familyId: kid.familyId,
                  rosterVersion: kid.rosterVersion,
                  consentId: consent.consentId,
                  requestId: const Uuid().v4(),
                  nickname: bowel ? '豆豆' : '弟弟',
                  parentRole: 'mother',
                ),
                token,
              );
            }
          } on ApiFailure catch (e) {
            if (e.code != 'registration_consent_required') rethrow;
            await t.pump(const Duration(seconds: 1));
          }
        }
        fail('缺少模拟同意');
      });
    }
    final token = (await vault.read(key: IdentityRepository.sessionKey))!;
    final digest = sha256.convert(token.codeUnits).toString();
    if (restore) {
      expect(await vault.read(key: marker) == digest, isTrue);
    } else {
      await vault.write(key: marker, value: digest);
    }
    if (!common || restore) await launch();
    if (medication) {
      await hit('常用记录');
      await see(' · 豆豆（');
      final labels = t
          .widgetList<Text>(find.textContaining(' · 豆豆（'))
          .map((x) => x.data!)
          .toSet()
          .toList();
      expect(labels, hasLength(2));
      Future<void> review(String name, String time) async {
        await t.enterText(find.byType(TextField).first, name);
        await t.enterText(find.byType(TextField).last, time);
        await hit('核对用药');
        await see('核对已发生');
      }

      await hit('本人 · 确认用药');
      await see('本机历史 · 0');
      await hit('返回');
      for (final label in labels) {
        await hit(label);
        await hit('确认用药');
        final first = label == labels.first;
        await see('本机历史 · ${restore && first ? 2 : 0}');
        if (first) {
          if (!restore) {
            await review('星云虚构片', '2025-01-01 23:50:00');
            await hit('取消');
            await see('本机历史 · 0');
            await review('星云虚构片', '2025-01-01 23:50:00');
            await hit('确认已用药');
            await see('本机历史 · 1');
            await review('月牙虚构片', '2025-01-02 00:20:00');
            await see('前后 30 分钟');
            await hit('已核对，另记一次');
            await see('本机历史 · 2');
            await hit('撤销误记');
            await hit('确认撤销');
          }
          await see('已撤销 ·');
          await see('星云虚构片 · 2025-01-01 23:50:00 · 小禾');
          await see('月牙虚构片 · 2025-01-02 00:20:00 · 小禾');
        }
        await hit('返回');
      }
      return;
    }
    if (bowel) {
      await hit('常用记录');
      await see(' · 豆豆（');
      final labels = t
          .widgetList<Text>(find.textContaining(' · 豆豆（'))
          .map((x) => x.data!)
          .toSet()
          .toList();
      expect(labels, hasLength(2));
      await hit('本人 · 记录排便');
      await see('排便历史 · ${restore ? 1 : 0} 次');
      if (!restore) {
        await t.enterText(find.byType(TextField).first, '2099-02-30 12:00:00');
        await hit('确认记录排便');
        await see('请核对实际');
        await t.enterText(find.byType(TextField).first, '2025-01-02 03:04:05');
        await hit('确认记录排便');
        await see('已记录排便');
      }
      await see('2025-01-02 03:04:05 · 小禾');
      await hit('返回');
      for (final label in labels) {
        await hit(label);
        await see('正在记录 · $label');
        await hit('记录排便');
        final first = label == labels.first;
        await see('排便历史 · ${restore && first ? 1 : 0} 次');
        if (first) {
          if (!restore) {
            await t.enterText(find.byType(TextField).last, '虚构备注甲');
            link.loseBowel = true;
            await hit('确认记录排便');
            await see('已暂存');
            expect(find.text('虚构备注甲'), findsNothing);
            await hit('刷新核权');
            await see('待核验草稿');
            await hit('重试原记录');
            await see('已记录排便');
          }
          await see('排便历史 · 1 次');
          await see('虚构备注甲');
          await see(' · 小禾');
        } else {
          expect(find.textContaining('虚构备注甲'), findsNothing);
          if (!restore) {
            link.offline = true;
            await hit('刷新核权');
            await see('离线，仅可暂存');
            link.offline = false;
            await t.enterText(find.byType(TextField).last, '虚构备注乙');
            final before = link.attempts;
            final old = t
                .widget<FilledButton>(find.widgetWithText(FilledButton, '暂存草稿'))
                .onPressed!;
            old();
            old();
            await see('已暂存');
            await hit('刷新核权');
            await see('待核验草稿');
            old();
            await t.pumpAndSettle();
            expect(link.attempts, before);
            await see('排便历史 · 0 次');
          } else {
            await see('待核验草稿');
            await see('虚构备注乙');
            await hit('重试原记录');
            await see('已记录排便');
            await see('排便历史 · 1 次');
          }
        }
        await hit('返回');
      }
      return;
    }
    Future<void> feed(String button, String child) async {
      await hit(button);
      await see('喂养记录');
      await see(' · $child（');
      if (!restore) {
        await t.pumpAndSettle();
        final fields = find.byType(TextField);
        await t.enterText(fields.at(0), '0');
        await hit('确认保存本次喂养');
        await see('数量须大于');
        await t.enterText(fields.at(0), child == '豆豆' ? '120' : '80');
        await t.enterText(fields.at(1), '姥姥');
        await t.enterText(fields.at(2), '$child 早饭');
        link.offline = true;
        await hit('确认保存本次喂养');
        await see('网络不可用');
        link.offline = false;
        await hit('确认保存本次喂养');
        await see('喂养已保存');
      }
      final input = find.byType(TextField).first;
      if (!restore) {
        await t.enterText(input, '120');
        await hit('亲喂（分钟）');
        expect(t.widget<TextField>(input).controller!.text, isEmpty);
        await t.enterText(input, '1.5');
        await hit('确认保存本次喂养');
        await see('请输入 1 至 1440');
        await t.enterText(input, '15');
        await hit('确认保存本次喂养');
        await see('亲喂 · 15 分钟');
        await t.enterText(input, '18');
        link.offline = true;
        await hit('确认保存本次喂养');
        await see('网络不可用');
        link.offline = false;
        await hit('返回');
        await hit(button);
      }
      await see('待核验草稿');
      expect(t.widget<TextField>(input).controller!.text, '18');
      await see('亲喂 · 15 分钟');
      await t.drag(find.byType(ListView).last, const Offset(0, -500));
      await t.pumpAndSettle();
      await see('记录人 · 小禾');
      await see('实际喂养人 · 姥姥');
      await see('备注 · $child 早饭');
      await see(child == '豆豆' ? '120.0 毫升' : '80.0 毫升');
      expect(
        find.textContaining(child == '豆豆' ? '弟弟 早饭' : '豆豆 早饭'),
        findsNothing,
      );
      final lines = t
          .widgetList<Text>(find.byType(Text))
          .map((v) => v.data ?? '')
          .where(
            (v) =>
                v.contains('记录人 ·') ||
                v.contains(' 毫升 · ') ||
                v.contains(' 分钟 · '),
          )
          .join();
      final key = 'feed-test-$child';
      if (restore) {
        expect(await vault.read(key: key), lines);
        expect(link.history.map((r) => r.amount), [
          15,
          child == '豆豆' ? 120 : 80,
        ]);
        await hit('确认保存本次喂养');
        await see('喂养已保存');
        await hit('返回');
        await hit(button);
        await see('亲喂 · 18 分钟');
        expect(find.textContaining('待核验草稿'), findsNothing);
        expect(t.widget<TextField>(input).controller!.text, isEmpty);
        expect(link.history.map((r) => r.unit), ['分钟', '分钟', '毫升']);
        expect(link.history.map((r) => r.amount), [
          18,
          15,
          child == '豆豆' ? 120 : 80,
        ]);
      } else {
        await vault.write(key: key, value: lines);
      }
      await hit('返回');
      await t.pumpAndSettle();
    }

    Future<void> records() async {
      await hit('常用记录');
      await see(' · 豆豆（');
      final label = t.widget<Text>(find.textContaining(' · 豆豆（').last).data!;
      await hit(label);
      await see('新建并记一次');
      await hit('记录入睡或醒来（按授权共享）');
      const stamp = 'sleep-check-start';
      if (!restore) {
        await see('当前没有可见');
        link.offline = true;
        await hit('确认现在入睡');
        await see('本机草稿待核验');
        link.offline = false;
        await hit('重新核权');
        await see('待核验草稿');
        await see('当前没有可见');
        link.loseStart = true;
        await hit('按原时间重试');
        await see('本机草稿待核验');
        await hit('重新核权');
      }
      await see('睡眠中 · 入睡于');
      await see('记录人 · 小禾');
      await see('待核验草稿');
      final start = t.widget<Text>(find.textContaining('睡眠中 · 入睡于')).data!;
      if (restore) {
        expect(start, await vault.read(key: stamp));
        await hit('按原时间重试');
        await see('已记录入睡');
        await see(start);
        await t.enterText(find.byType(TextField).last, '2020-01-01 00:00:00');
        await hit('记录醒来');
        await see('醒来早于入睡');
        await see(start);
        await t.enterText(find.byType(TextField).last, '');
        link.offline = true;
        await hit('记录醒来');
        await see('本机草稿待核验');
        link.offline = false;
        await hit('重新核权');
        await see('待核验草稿 · 醒来');
        link.loseEnd = true;
        await hit('按原时间重试');
        await see('本机草稿待核验');
        await hit('重新核权');
        await see('已结束');
        await hit('按原时间重试');
        await see('已记录醒来');
        await see('入睡 ${start.split('入睡于 ').last} · 小禾');
        await see('醒来 ');
        await hit('确认现在入睡');
        await see('睡眠中 · 入睡于');
        await see('已结束');
        expect(find.textContaining('待核验草稿'), findsNothing);
      } else {
        await vault.write(key: stamp, value: start);
      }
      await hit('返回');
      if (common) await feed('记录一次喂养（按授权共享）', '豆豆');
      if (!restore) {
        for (final name in ['洗澡', '散步']) {
          await t.enterText(find.byType(TextFormField).last, name);
          await hit('新建并记一次');
          await see('记一次 · $name');
        }
      } else {
        await see('记一次 · 洗澡');
        await hit('记一次 · 洗澡');
        await see('第 3 次 · 洗澡 · 2027-01-01 00:01:00');
      }
      await see('第 1 次 · 洗澡 · 2026-12-31 23:59:00');
      await see('第 2 次 · 散步 · 2026-12-31 23:59:00');
      await see('首页入口 · 阅读');
      await see('首页入口 · 喂养');
      link.offline = true;
      await hit('记一次 · 洗澡');
      await see('无法确认权限');
      expect(find.textContaining('洗澡'), findsNothing);
      link.offline = false;
      await hit('常用记录');
      await see(label);
      await hit(label);
      await see('记一次 · 洗澡');
      expect(find.textContaining(restore ? '第 4 次' : '第 3 次'), findsNothing);
      await hit('收起常用记录');
      await see('首页入口 · 阅读');
    }

    if (restore) {
      if (common) {
        await see('首页入口 · 阅读');
        expect(find.text('首页入口 · 喂养'), findsNothing);
        await visit();
        await hit('调整常用入口');
        await hit('显示喂养');
        await hit('完成调整');
      }
      await see('首页入口 · 阅读');
      await see('首页入口 · 喂养');
      expect(find.text('收起设置'), findsNothing);
      if (common) await feed('首页入口 · 喂养', '弟弟');
      if (custom) await records();
      if (const bool.fromEnvironment('CHECK_EXPIRY')) {
        link.offline = true;
        await hit('按人选择首页');
        await see('无法确认权限');
        expect(find.textContaining('豆豆'), findsNothing);
        debugPrint('等待撤回豆豆代管');
        await t.pump(const Duration(seconds: 15));
        link.offline = false;
        await hit('按人选择首页');
        await see('首页入口 · 喂养');
        expect(find.textContaining('豆豆'), findsNothing);
        expect(find.text('首页入口 · 阅读'), findsNothing);
        if (custom) {
          await hit('常用记录');
          await see(' · 弟弟（');
          expect(find.textContaining('豆豆'), findsNothing);
          expect(find.textContaining('洗澡'), findsNothing);
        }
      }
      await vault.delete(key: marker);
      return;
    }
    await hit('按人选择首页');
    await see(' · 豆豆（');
    String label(String name) =>
        t.widget<Text>(find.textContaining(' · $name（').first).data!;
    final a = label('豆豆'), b = label('弟弟');
    await hit(a);
    await see('阅读');
    {
      link.offline = true;
      await hit('阅读');
      await see('无法确认权限');
      expect(find.text(a), findsNothing);
      link.offline = false;
      await hit('按人选择首页');
      await see(' · 豆豆（');
      await hit(a);
      await see('阅读');
      await hit('阅读');
    }
    await see('首页入口 · 阅读');
    await hit(b);
    await see('正在设置 · $b');
    expect(find.text('首页入口 · 阅读'), findsOneWidget);
    await hit('喂养');
    await see('首页入口 · 喂养');
    await hit('收起设置');
    await see('首页入口 · 阅读');
    await see('首页入口 · 喂养');
    expect(find.text('收起设置'), findsNothing);
    if (common) await feed('首页入口 · 喂养', '弟弟');
    if (custom) await records();
    if (common) {
      await hit('调整常用入口');
      await hit('显示喂养');
      await hit('完成调整');
      await see('首页入口 · 阅读');
      expect(find.text('首页入口 · 喂养'), findsNothing);
    }
  });
}

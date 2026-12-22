import 'dart:io';

import 'package:yangyang/features/reminders.dart' show alerts, vault;

import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';

import 'package:yangyang/features/diary_store.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'accounts.dart';

import 'package:yangyang/features/family_space.dart';
import 'package:yangyang/features/backup_scope.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const cold = String.fromEnvironment('YY_SCOPE_COLD');
  if (cold == 'pair') {
    // Direct simulator launches deliver platform semantics after main().
    setUpAll(() async {
      await Future<void>.delayed(const Duration(seconds: 1));
    });
  }
  testWidgets('家人入口切家往返', (t) async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    c.listen(identityProvider, (_, _) {});
    final repo = c.read(identityProvider);
    // Two launches of the same installation. Stop the local API before read.
    final marker = '${IdentityRepository.sessionKey}.cold89';
    if (cold == 'pair' && await vault.read(key: marker) == 'ready') {
      final saved = (await repo.personalQuota())!;
      expect(saved.ownDevice, isTrue);
      final prefix = '${IdentityRepository.sessionKey}.scope.${saved.owner}';
      expect(await vault.read(key: '$prefix.照片'), '云');
      expect(await vault.read(key: '$prefix.视频'), '自有设备');
      final selected = await vault.read(key: '$prefix.个人');
      final local = await diaryRows(saved.owner);
      expect(local.map((r) => r['body']), contains('我的私密记录'));
      expect(
        personalTexts(saved.owner, selected == '1', local).single.body,
        '勾选的日记',
      );
      await vault.delete(key: marker);
      debugPrint('BACKUP_SCOPE_COLD_OK');
      return;
    }
    final n = DateTime.now().millisecondsSinceEpoch % 1000000;
    String phone(int i) => '139${(n * 10 + i).toString().padLeft(8, "0")}';

    final client = http.Client();
    addTearDown(client.close);
    final api = ApiClient(Transport(client));
    final original = await testSession(api, phone(0), '禾');
    await repo.login(phone(0), testPassword);
    final owner = (await repo.diaryOwner())!;
    final here = await repo.authenticated((a, t) => a.deviceBoard(t));
    await api.approveDevice(
      DeviceApproval(
        password: testPassword,
        recover: false,
        code: here.here.code,
      ),
      original.token,
    );
    final peers = <SignIn>[];
    final labels = ['风筝甲', '纸船乙'];
    final paths = <String>[];
    final ids = <String>[];
    for (final i in [0, 1]) {
      final peer = await testSession(api, phone(i + 1), labels[i]);
      peers.add(peer);
      final invite = await api.invitePartner(
        PartnerRequest(
          yangyangId: owner,
          requestId: const Uuid().v4(),
          intent: 'new_family',
        ),
        peer.token,
      );
      await repo.authenticated((a, t) async {
        final h = await a.acceptPartner(
          InvitationAction(invitationId: invite.invitationId),
          t,
        );
        ids.add(h.familyId);
        var scope = (await a.lifeBoard(t)).scopes
            .singleWhere((s) => s.family == h.familyId);
        paths.add(
          (await openAttachments(owner, h.familyId, scope.member)).path,
        );
        for (var j = 0; j <= 2 * i; j++) {
          scope = await a.changeLifeScope(
            LifeScope.fromJson({...scope.toJson(), 'enabled': !scope.enabled}),
            t,
          );
        }
        await a.syncLife(
          LifeRequest(
            author: owner,
            family: h.familyId,
            rosterVersion: scope.revision,
            record: const Uuid().v4(),
            version: 0,
            readers: [LifeReader(publicId: peer.profile.yangyangId)],
            content: '分享${labels[i]}',
          ),
          t,
        );
      });
    }
    expect(paths.toSet(), hasLength(2));
    await File('${paths.first}/sample').writeAsString('甲');
    expect(await File('${paths.last}/sample').exists(), isFalse);
    await diaryRows(
      owner,
      append: {
        'author': owner,
        'subject': '禾',
        'body': '我的私密记录',
        'date': false,
        'backup': false,
        'time': DateTime.now().toIso8601String(),
      },
    );
    await diaryRows(
      owner,
      append: {
        'author': owner,
        'subject': '禾',
        'body': '勾选的日记',
        'date': false,
        'backup': true,
        'time': DateTime.now().toIso8601String(),
      },
    );
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await t.pumpAndSettle();
    Future<void> wait(Finder f) async {
      for (int i = 0; i < 120 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(
        f,
        findsOneWidget,
        reason: t
            .widgetList<Text>(find.byType(Text))
            .map((w) => w.data)
            .join("|"),
      );
    }

    Future<void> hit(Finder f) async {
      await wait(f);
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await hit(find.byTooltip('提醒与免打扰'));
    await hit(find.byTooltip('免费额度'));
    await wait(find.text('个人云空间 · 5 GB'));
    await wait(find.text('秧秧 ID · $owner'));
    await wait(find.textContaining('手机丢失'));
    await wait(find.text('模拟同步进度 0/4'));
    await hit(find.text('核对同步和备份内容'));
    await wait(find.text('照片 · 仅本机'));
    await hit(find.text('照片存到云'));
    await wait(find.text('照片 · 云'));
    await hit(find.text('视频存到自有设备'));
    await wait(find.text('视频 · 自有设备'));
    await wait(find.text('本机加密，仅含逐篇勾选的 0 篇'));
    await hit(find.text('个人备份 · 私人日记'));
    await wait(find.text('本机加密，仅含逐篇勾选的 1 篇'));
    await hit(find.byKey(ValueKey('backup-${ids.first}')));
    await wait(find.text('本人已分享文字 1 条'));
    expect(find.text('本人已分享文字 0 条'), findsOneWidget);
    for (
      var i = 0;
      i < 100 && find.textContaining('秧秧占用').evaluate().isEmpty;
      i++
    ) {
      await t.pump(const Duration(milliseconds: 100));
    }
    final space = t.widget<Text>(find.textContaining('秧秧占用')).data!;
    debugPrint(space);
    expect(
      RegExp(r'([0-9]+) 字节').allMatches(space).map((m) => int.parse(m[1]!)),
      allOf(hasLength(2), everyElement(greaterThan(0))),
    );
    await hit(find.text('上传样例 1 · 4000 字节'));
    await wait(find.text('已达 80%，请检查用量'));
    await hit(find.text('上传样例 2 · 750 字节'));
    await wait(find.text('已达 95%，请清理或迁移'));
    await hit(find.text('上传样例 3 · 250 字节'));
    await wait(find.text('已用 5000 / 5000 字节'));
    await wait(find.text('模拟同步进度 3/4'));
    final stamp = t.widget<Text>(find.textContaining('最近试存时间')).data!;
    expect(stamp, contains('-'));
    await hit(find.text('上传样例 4 · 250 字节'));
    await wait(find.text('样例 4 空间不足，未备份'));
    await wait(find.text(stamp));
    await hit(find.text('导出样例 1'));
    await wait(find.text('已导出到本机并读回春游样例 1'));
    await hit(find.text('试存并读回虚构样例'));
    await wait(find.text('本机读回一致，未备份'));
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      alerts,
      (call) async => [0, 100],
    );
    await hit(find.textContaining('刷新本机空间'));
    await wait(find.textContaining('手机空间不足'));
    expect(
      t
          .widget<OutlinedButton>(
            find.widgetWithText(OutlinedButton, '试存并读回虚构样例'),
          )
          .onPressed,
      isNull,
    );
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(alerts, null);
    await hit(find.text('自有设备'));
    await wait(find.text('已保存到本机'));
    await hit(find.textContaining('刷新本机空间'));
    await t.pumpAndSettle();
    await hit(find.text('试存并读回虚构样例'));
    await wait(find.text('模拟自有设备读回一致，未备份'));
    await hit(find.byType(BackButton));
    await t.pumpAndSettle();
    await hit(find.byTooltip('免费额度'));
    await wait(find.text(stamp));
    await hit(find.text('核对同步和备份内容'));
    await wait(find.text('照片 · 云'));
    await wait(find.text('本人已分享文字 1 条'));
    await wait(find.text('本机加密，仅含逐篇勾选的 1 篇'));
    await wait(find.text('样例 1 · 模拟试存校验一致，未备份'));
    await wait(find.text('样例 4 · 未备份'));
    await hit(find.text('上传样例 1 · 4000 字节'));
    await wait(find.text('样例 1 已在模拟云端'));
    await wait(find.text(stamp));
    expect(find.textContaining('已达'), findsNothing);
    await hit(find.byType(BackButton));
    await hit(find.byTooltip('返回首页'));
    await t.pumpAndSettle();
    await hit(find.text('小家与邀请'));
    await hit(find.text('切换家庭'));
    for (final (step, i) in [0, 1, 0].indexed) {
      await hit(find.textContaining(ids[i].substring(0, 8)));
      await wait(find.textContaining(labels[i]));
      expect(find.textContaining(labels[1 - i]), findsNothing);
      await hit(find.text('联网核对同步文字'));
      await wait(find.text('分享${labels[i]}'));
      expect(find.text('分享${labels[1 - i]}'), findsNothing);
      expect(find.text('接收版本 ${1 + i * 2}'), findsOneWidget);
      await hit(find.text('关闭'));
      if (step == 2) break;
      await hit(find.textContaining('切换家庭'));
    }
    await hit(find.text('联网核对成员授权'));
    await wait(find.text('本机可申请发送文字'));
    expect(find.textContaining(peers.first.profile.yangyangId), findsOneWidget);
    expect(find.textContaining(peers.last.profile.yangyangId), findsNothing);
    await hit(find.text('关闭'));
    final family = (await api.myFamilies(original.token)).items
        .singleWhere((h) => h.familyId == ids.first);
    final before = await repo.authenticated((a, t) => a.lifeBoard(t));
    final selected = grantKey(
      before.scopes.singleWhere((s) => s.family == ids.first),
    );
    expect(familyTexts(owner, selected, before).single.body, '分享风筝甲');
    await api.managePartnership(
      PartnershipAction(
        familyId: ids.first,
        rosterVersion: family.rosterVersion,
        action: 'stop',
      ),
      original.token,
    );
    final after = await repo.authenticated((a, t) => a.lifeBoard(t));
    expect(familyTexts(owner, selected, after), isEmpty);
    await api.renameSelf(const Nickname(nickname: '纸船乙'), peers.first.token);
    await hit(find.text('联网核对成员授权'));
    await wait(find.text('本机不可发送文字'));
    expect(
      find.textContaining('纸船乙（${peers.first.profile.yangyangId}）'),
      findsOneWidget,
    );
    expect(find.text('本机可申请发送文字'), findsNothing);
    await hit(find.text('关闭'));
    await hit(find.text('时光'));
    await wait(find.text('我的私密记录'));
    expect(await repo.freeGB(), 5);
    expect((await repo.personalQuota())!.ownDevice, isTrue);
    if (cold == 'pair') {
      await vault.write(key: marker, value: 'ready');
      debugPrint('BACKUP_SCOPE_WRITE_OK');
      return;
    }
    await repo.signOut();
    await t.pumpAndSettle();
    expect(find.text('我的私密记录'), findsNothing);
    expect(await repo.personalQuota(), isNull);
    await repo.login(phone(1), testPassword);
    final second = (await repo.personalQuota())!;
    expect(second.owner, peers.first.profile.yangyangId);
    expect(await repo.freeGB(), 5);
    expect(second.ownDevice, isFalse);
    final device = await repo.authenticated((a, t) => a.deviceBoard(t));
    await api.approveDevice(
      DeviceApproval(
        password: testPassword,
        recover: false,
        code: device.here.code,
      ),
      peers.first.token,
    );
    await hit(find.byType(BackButton));
    await hit(find.byType(BackButton));
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await t.pumpAndSettle();
    await hit(find.byTooltip('提醒与免打扰'));
    await hit(find.byTooltip('免费额度'));
    await wait(find.text('模拟同步进度 0/4'));
    await wait(find.textContaining('最近试存时间（模拟样例） · 暂无记录'));
    await hit(find.text('核对同步和备份内容'));
    await wait(find.text('照片 · 仅本机'));
    await wait(find.text('视频 · 仅本机'));
    expect(
      t
          .widget<SwitchListTile>(
            find.widgetWithText(SwitchListTile, '个人备份 · 私人日记'),
          )
          .value,
      isFalse,
    );
    expect(find.text(stamp), findsNothing);
    await hit(find.byType(BackButton));
    await hit(find.byTooltip('返回首页'));
    await hit(find.text('私人日记'));
    await wait(find.textContaining('原件仅存本机'));
    await t.enterText(find.byType(TextField).last, '虚构春游日记');
    FocusManager.instance.primaryFocus?.unfocus();
    await hit(find.text('保存到本机'));
    await wait(find.text('已加密保存在本机'));
    await repo.signOut();
  });
}

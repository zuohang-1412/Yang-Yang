import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/anniversary.dart';
import 'package:yangyang/features/archive_marks.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'accounts.dart';

class _Link extends Transport {
  bool offline = false;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) throw const ApiFailure('network');
    return super.send(method, path, body: body, token: token);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('个人往事、另一方解除与新关系', (t) async {
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = _Link();
    final api = ApiClient(link);
    final repo = IdentityRepository(api, vault);
    final c = ProviderContainer(
      overrides: [identityProvider.overrideWithValue(repo)],
    );
    addTearDown(c.dispose);
    addTearDown(link.close);
    Future<void> wait(String label) async {
      for (int i = 0; i < 120 && !t.any(find.text(label)); i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.text(label), findsWidgets, reason: label);
    }

    Future<void> hit(String label) async {
      await wait(label);
      final f = find.text(label).last;
      await Scrollable.ensureVisible(t.element(f), alignment: 0.45);
      await t.pumpAndSettle();
      debugPrint('STEP $label');
      await t.tap(f);
      await t.pumpAndSettle();
    }

    const story = '虚构雨夜的灯';
    const marker = 'cold.archive.127';
    final cold = await vault.read(key: marker) != null;
    final base = DateTime.now().millisecondsSinceEpoch % 1000000;
    String phone(int i) =>
        '139${base.toString().padLeft(6, "0")}${Platform.isIOS ? 1 : 2}$i';
    if (!cold) {
      await testAccount(repo, phone(1), '虚构小禾');
    }
    final owner = (await repo.diaryOwner())!;
    Future<({SignIn user, FamilyOverview home})> pair(int i) async {
      final user = await testSession(api, phone(i), '虚构家人$i');
      final invite = await api.invitePartner(
        PartnerRequest(
          yangyangId: owner,
          requestId: const Uuid().v4(),
          intent: 'new_family',
        ),
        user.token,
      );
      final home = await repo.authenticated(
        (a, t) => a.acceptPartner(
          InvitationAction(invitationId: invite.invitationId),
          t,
        ),
      );
      return (user: user, home: home);
    }

    final first = cold ? null : await pair(2);
    if (!cold) {
      await diaryRows(
        owner,
        appendActive: () => true,
        append: {
          'author': owner,
          'kind': '日记',
          'subject': '自己',
          'body': story,
          'time': DateTime.now().toIso8601String(),
        },
      );
    }
    final row = (await diaryRows(owner)).single;
    expect(row['body'], story);
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await t.pumpAndSettle();
    await hit('时光');
    if (!cold) {
      await hit('记录详情与编辑');
      await hit('收入往事归档');
      await hit('仅本机');
      await wait('已收入往事归档');
      expect((await api.personalArchive(first!.user.token)).items, isEmpty);
      expect((await checkArchive(repo, owner)).items, isEmpty);
      await t.tap(find.byTooltip('更多时光选项'));
      await t.pumpAndSettle();
      await hit('往事归档');
      await hit('记录详情与编辑');
      await hit('移出往事归档');
      await hit('仅本机');
      await wait('已移出往事归档');
      await hit('日记');
      await hit('记录详情与编辑');
      await hit('收入往事归档');
      await hit('同步本篇设置');
      await wait('已收入往事归档');
      final mark = (await checkArchive(repo, owner)).items.single;
      expect(mark.story, isNot(row['id']));
      expect(mark.story, archiveKey(owner, row['id']));
      final otherLink = Transport();
      addTearDown(otherLink.close);
      final second = await testSession(api, phone(1), '虚构小禾');
      expect((await api.personalArchive(second.token)).items, isEmpty);
      await repo.authenticated((a, t) async {
        final code = (await a.deviceBoard(t)).pending.single.code;
        await a.approveDevice(
          DeviceApproval(password: testPassword, recover: false, code: code),
          t,
        );
      });
      Future<void> otherDevice(bool archived, int version) async {
        await ApiClient(otherLink).markPersonal(
          ArchiveChange(
            owner: owner,
            story: mark.story,
            version: version,
            archived: archived,
          ),
          second.token,
        );
      }

      await otherDevice(false, 1);
      await wait(story);
      link.offline = true;
      await otherDevice(true, 2);
      expect(find.text(story), findsOneWidget);
      link.offline = false;
      for (int n = 0; n < 120 && t.any(find.text(story)); n++) {
        await t.pump(const Duration(milliseconds: 100));
      }
    }
    expect(find.text(story), findsNothing);
    await t.tap(find.byTooltip('更多时光选项'));
    await t.pumpAndSettle();
    await hit('往事归档');
    await wait(story);
    await hit('待办');
    await hit('纪念日');
    await wait('添加纪念日');
    if (cold) {
      await wait('相识日');
      expect(await anniversary(owner, '相识'), '2023-02-01');
      expect(await memories(owner), isEmpty);
      debugPrint('COLD127 OK');
      return;
    }
    Future<void> setDate(String value) async {
      await hit('选择日期');
      Navigator.of(t.element(find.byType(DatePickerDialog)))
          .pop(DateTime.parse(value));
      await t.pumpAndSettle();
    }

    await hit('添加纪念日');
    await hit('相识日');
    await setDate('2020-01-01');
    await hit('提前 3 天');
    await hit('保存纪念日');
    await wait('相识日');
    expect(await anniversaryLead(owner, '相识'), 3);
    link.offline = true;
    await hit('相识日');
    await hit('不提醒');
    await hit('保存纪念日');
    for (int n = 0; n < 80 && await anniversaryLead(owner, '相识') != null; n++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(await anniversaryLead(owner, '相识'), isNull);
    await hit('相识日');
    await hit('2020-01-01');
    Navigator.of(t.element(find.byType(DatePickerDialog)))
        .pop(DateTime(2023, 2, 1));
    await t.pumpAndSettle();
    await hit('保存纪念日');
    await wait('已离线暂存，联网后请核对并保存');
    link.offline = false;
    Future<PartnershipState> act(String action, int version) =>
        api.managePartnership(
          PartnershipAction(
            familyId: first!.home.familyId,
            action: action,
            rosterVersion: version,
          ),
          first.user.token,
        );
    await act('end', (await act('preview', 0)).rosterVersion);
    await checkArchive(repo, owner);
    await wait('相识日 · 2020-01-01');
    expect(await anniversaryLead(owner, '相识'), isNull);
    await hit('隐藏');
    await wait('查看已隐藏');
    expect(find.text('相识日 · 2020-01-01'), findsNothing);
    await hit('查看已隐藏');
    await hit('取消隐藏');
    await wait('隐藏');
    await hit('删除回忆');
    await hit('确认删除');
    await wait('还没有归档的纪念日');
    final next = await pair(3);
    expect((await api.personalArchive(next.user.token)).items, isEmpty);
    await hit('待核对 · 相识日 · 2023-02-01 · 不参与提醒');
    await hit('保存纪念日');
    await wait('相识日');
    await checkArchive(repo, owner);
    expect(await anniversary(owner, '相识'), '2023-02-01');
    expect((await diaryRows(owner)).single['body'], story);
    await vault.write(key: marker, value: owner);
    debugPrint('ARCHIVE127 OK');
  });
}

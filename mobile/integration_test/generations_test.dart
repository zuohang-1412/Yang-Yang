import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'care_route.dart';
import 'accounts.dart';

class _Link extends Transport {
  bool offline = false;
  final paths = <String>[];
  SleepRequest? saved;
  int blocked = 0, writes = 0;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (path.endsWith('/sleep-start')) writes++;
    if (offline) {
      blocked++;
      throw const ApiFailure('network');
    }
    paths.add(path);
    if (path.endsWith('/sleep-start')) saved = SleepRequest.fromJson(body!);
    return super.send(method, path, body: body, token: token);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('三代换班', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = _Link();
    addTearDown(link.close);

    const phase = int.fromEnvironment('PHASE');

    final repo = IdentityRepository(ApiClient(link), vault);
    final c = ProviderContainer(
      overrides: [identityProvider.overrideWithValue(repo)],
    );
    addTearDown(c.dispose);
    Future<void> hit(String label) async {
      debugPrint('点击 $label');
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle(
        const Duration(milliseconds: 50),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );

      final f = find.text(label);
      for (var i = 0; i < 60 && f.evaluate().isEmpty; i++) {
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
        i < 100 && find.textContaining(text).evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 50));
      }
      expect(find.textContaining(text), findsWidgets, reason: text);
    }

    expect(Transport.origin, startsWith('http://127.0.0.1:'));
    final other = Transport();
    addTearDown(other.close);
    final api = ApiClient(other);
    const uuid = Uuid();
    const slot = 'generations-session';
    Future<void> refresh() async {
      await t.tap(find.byTooltip('刷新照护权限'));
      await t.pumpAndSettle();
    }

    Future<void> open() async {
      await t.pumpWidget(
        UncontrolledProviderScope(container: c, child: const YangYangApp()),
      );
      await see('按人选择首页');
      await hit('家人');
      await openGrantRoute(t);
    }

    Future<String> session() async =>
        (await vault.read(key: IdentityRepository.sessionKey))!;
    String digest(String value) => sha256.convert(value.codeUnits).toString();
    if (phase == 2) {
      final token = await session();
      expect(digest(token) == await vault.read(key: slot), isTrue);
      await open();
      await hit('睡眠记录');
      await see('待核验草稿');
      expect(link.writes, 0);
      link.paths.clear();
      final stale = (jsonDecode(
        (await vault.read(key: '$slot.rejected'))!,
      ) as List).cast<String>();
      expect(stale, hasLength(2));
      for (final id in stale) {
        final draft = await repo.sleepDraft(
          id,
          IdentityRepository.sessionRevision.value,
        );
        expect(draft, isNotNull);
        expect(draft!.request.target, id);
      }
      await hit('按原时间重试');
      await see('已记录入睡');
      expect(
        link.paths.indexOf('/v1/sleep-current'),
        inInclusiveRange(0, link.paths.indexOf('/v1/sleep-start') - 1),
      );
      expect(link.writes, 1);
      final request = link.saved!;
      expect(stale, isNot(contains(request.target)));
      await api.sleepStart(request, token);
      final row = (await api.sleepCurrent(
        FeedScope(target: request.target),
        token,
      )).items.single;
      expect(row.author, '云姨');
      expect(DateTime.parse(row.occurred), DateTime.parse(request.occurred));
      await t.pumpWidget(const SizedBox.shrink());
      return;
    }
    expect(phase, 1);
    final suffix = DateTime.now().microsecondsSinceEpoch.toString().substring(
      9,
    );
    FlutterSecureStorage store(String name) => FlutterSecureStorage(
      aOptions: AndroidOptions(storageNamespace: name),
      iOptions: IOSOptions(
        accountName: name,
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final mom = store('generationMother'), dad = store('generationFather');
    final motherRepo = IdentityRepository(api, mom),
        fatherRepo = IdentityRepository(api, dad);
    final mother = (await testAccount(
      motherRepo,
      '139${suffix}1',
      '虚构禾',
    )).profile;
    final father = (await testAccount(
      fatherRepo,
      '139${suffix}2',
      '阿远',
    )).profile;
    final m = (await mom.read(key: IdentityRepository.sessionKey))!;
    final f = (await dad.read(key: IdentityRepository.sessionKey))!;
    Future<void> mount(IdentityRepository user) async {
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
      await t.pumpWidget(
        ProviderScope(
          overrides: [identityProvider.overrideWithValue(user)],
          child: const YangYangApp(),
        ),
      );
      await see('按人选择首页');
    }

    await mount(motherRepo);
    await hit('家人');
    await hit('邀请伴侣');
    await t.enterText(find.byType(TextField).last, father.yangyangId);
    await hit('核对身份');
    await hit('确认发送');
    await mount(fatherRepo);
    await hit('家人');
    await hit('查看邀请');
    await hit('接受并建家');
    await hit('确认接受并建家');
    await see('2 位家人');
    Future<FamilyOverview> home() async =>
        (await api.myFamilies(m)).items.single;
    final pair = await home();
    expect(pair.members.length, 2);
    final family = pair.familyId;
    await mount(motherRepo);
    await hit('家人');
    await hit('家庭管理');
    await hit('添加孩子');
    await t.enterText(find.byType(TextField).last, '豆豆');
    await hit('妈妈');
    await hit('下一步');
    await see('建档不会开通登录账号');
    await hit('我已获得监护人同意，为孩子建立档案');
    await hit('确认添加');
    await t.tap(find.byType(BackButton).last);
    await t.pumpAndSettle();
    await see('3 位成员 · 2 个账号');
    final trio = await home();
    expect(trio.members.length, 2);
    Future<String> member(String token) async =>
        (await api.localFamilies(token)).items.single.member;
    final sender = await member(m);
    final receiver = await member(f);
    Future<PhotoBoard> board(String ref, String token) =>
        api.photoBoard(PhotoScope(family: family, member: ref), token);
    final device = (await board(
      sender,
      m,
    )).devices.singleWhere((d) => d.member == receiver);
    const png =
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';
    final owner = (await motherRepo.diaryOwner())!;
    final title = '虚构旧合影$suffix';
    await diaryRows(
      owner,
      appendActive: () => true,
      append: {
        'author': owner,
        'journalFamily': family,
        'kind': '时光日记',
        'subject': '自己',
        'body': title,
        'time': DateTime.now().toIso8601String(),
        'photo': png,
      },
    );
    final asset = uuid.v4();
    final photo = await api.changePhoto(
      PhotoChange(
        family: family,
        member: sender,
        asset: asset,
        target: device.target,
        recipient: receiver,
        version: 0,
        access: 'original',
        data: png,
        digest: sha256.convert(base64Decode(png)).toString(),
      ),
      m,
    );
    Future<PhotoFile> read(String ref, String token, String kind) =>
        api.readPhotoFile(
          PhotoRead(
            family: family,
            member: ref,
            asset: asset,
            version: photo.version,
            kind: kind,
          ),
          token,
        );
    expect((await board(sender, m)).items.single.asset, asset);
    expect((await board(receiver, f)).items.single.asset, asset);
    expect((await read(receiver, f, 'original')).data, png);
    expect((await read(receiver, f, 'preview')).data, isNotEmpty);
    final elder = (await testAccount(repo, '139${suffix}3', '云姨')).profile;
    final g = await session();
    await vault.write(key: slot, value: digest(g));
    await mount(motherRepo);
    await hit('时光');
    await see(title);
    await mount(motherRepo);
    await hit('家人');
    await hit('家庭管理');
    await hit('豆豆');
    await hit('邀请长辈');
    await hit('姥姥');
    await t.enterText(find.byType(TextField).last, elder.yangyangId);
    await hit('核对长辈身份');
    await hit('发送长辈邀请');
    await mount(repo);
    await hit('家人');
    await see('豆豆的姥姥');
    await hit('查看长辈邀请');
    await hit('确认加入');
    await see('我是豆豆的姥姥');
    await mount(motherRepo);
    await hit('家人');
    await see('4 位成员 · 3 个账号');
    await hit('家庭管理');
    await hit('豆豆');
    await see('云姨 · 姥姥');
    await mount(repo);
    await hit('时光');
    await t.tap(find.byTooltip('搜索时光'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(EditableText).last, title);
    await hit('搜索');
    await see('没有找到匹配的记录');
    await t.tap(find.byTooltip('更多时光选项'));
    await t.pumpAndSettle();
    await hit('同步照片');
    await hit('${pair.name} · ${family.substring(0, 8)}');
    await see('已核对 · 本机设备');
    expect(find.text('查看预览'), findsNothing);
    await see('家庭 ${family.substring(0, 8)}');
    expect(find.text('仅缓存预览'), findsNothing);
    expect(find.text('原图已同步'), findsNothing);
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpAndSettle();
    final gran = await member(g);
    Future<void> verify() async {
      final h = await home();
      expect(h.members.map((p) => p.profile.yangyangId).toSet(), {
        mother.yangyangId,
        father.yangyangId,
        elder.yangyangId,
      });
      expect(h.children.single.nickname, '豆豆');
      expect(
        (await api.careOptions(m)).items.single.recipients.single.role,
        'maternal_grandmother',
      );
      expect((await board(gran, g)).items, isEmpty);
      expect(
        (await api.mediaBoard(
          MediaScope(family: family, member: gran),
          g,
        )).toJson().toString(),
        isNot(contains(asset)),
      );
      for (final kind in ['preview', 'original']) {
        await expectLater(
          read(gran, g, kind),
          throwsA(
            isA<ApiFailure>().having((e) => e.code, 'denial', 'unavailable'),
          ),
        );
      }
    }

    await verify();
    await open();
    final rejected = <String>[];
    for (final mode in ['revoke', 'expire', 'valid']) {
      debugPrint('三代换班 $mode');
      final now = DateTime.now().toUtc();
      final grant = await api.inviteCare(
        CareRequest(
          familyId: family,
          rosterVersion: (await home()).rosterVersion,
          childRef: trio.children.single.childRef,
          recipientRef: gran,
          category: 'sleep',
          access: 'record',
          startsAt: now.subtract(const Duration(seconds: 1)).toIso8601String(),
          endsAt: now
              .add(Duration(seconds: mode == 'expire' ? 15 : 1800))
              .toIso8601String(),
          requestId: uuid.v4(),
        ),
        m,
      );
      final id = CareRevocation(grantId: grant.grantId);
      await api.decideCare(
        CareDecision(grantId: grant.grantId, decision: 'accept'),
        g,
      );
      await api.takeCare(id, g);
      await refresh();
      await hit('睡眠记录');
      await see('暂无记录');
      expect(find.textContaining('待核验草稿'), findsNothing);
      link.offline = true;
      final before = link.blocked;
      await hit('确认现在入睡');
      await see('本机草稿待核验');
      expect(link.blocked, greaterThan(before));
      expect(link.writes, 0);
      if (mode == 'valid') {
        await vault.write(key: '$slot.rejected', value: jsonEncode(rejected));
        break;
      }
      rejected.add(grant.grantId);
      if (mode == 'revoke') {
        await api.revokeCare(id, m);
        await hit('返回');
      } else {
        await t.pump(
          DateTime.parse(grant.endsAt).difference(DateTime.now()) +
              const Duration(seconds: 1),
        );
        await t.pumpAndSettle();
      }
      link.paths.clear();
      link.offline = false;
      await refresh();
      await see(mode == 'revoke' ? '已撤销' : '已到期');
      expect(link.paths, contains('/v1/care-grants'));
      expect(find.text('睡眠记录'), findsNothing);
      expect(link.writes, 0);
      await verify();
    }
    await t.pumpWidget(const SizedBox.shrink());
  });
}

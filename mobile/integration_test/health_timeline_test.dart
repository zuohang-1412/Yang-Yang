import 'package:uuid/uuid.dart';

import 'dart:typed_data';

import 'package:yangyang/features/diary_store.dart';

import 'accounts.dart';

import 'package:crypto/crypto.dart';

import 'package:yangyang/api/client.g.dart' hide Archive;
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/health_profiles.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Link extends Transport {
  bool offline = false;
  Future<void> Function()? afterRead;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) throw const ApiFailure('network');
    final response = await super.send(method, path, body: body, token: token);
    if (path.endsWith('/timeline') && afterRead != null) {
      final hook = afterRead!;
      afterRead = null;
      await hook();
    }
    return response;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('家庭健康时间轴跨阶段逐人核权', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = _Link();
    addTearDown(link.close);
    final c = ProviderContainer(
      overrides: [
        identityProvider.overrideWithValue(
          IdentityRepository(ApiClient(link), vault),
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
      await t.pump(const Duration(milliseconds: 120));
      final f = find.text(label);
      for (var i = 0; i < 60 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(f, findsWidgets, reason: label);
      await Scrollable.ensureVisible(t.element(f.first), alignment: 0.5);
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
      final chip = find.ancestor(of: f, matching: find.byType(ChoiceChip));
      await t.tap(chip.evaluate().isEmpty ? f.last : chip.last);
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

    const cold = bool.fromEnvironment('READ_BACK');
    const marker = 'timeline-session-check';
    Future<void> open(String uid) async {
      await t.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          home: HealthProfiles(uid, repo, key: UniqueKey()),
        ),
      );
      await t.pumpAndSettle();
    }

    Future<void> fill(int index, String text) async {
      final field = find.byType(TextField).at(index);
      await t.ensureVisible(field);
      await t.enterText(field, text);
      await t.pump();
    }

    if (cold) {
      final digest = sha256
          .convert(
            (await vault.read(key: IdentityRepository.sessionKey))!.codeUnits,
          )
          .toString();
      expect(await vault.read(key: marker), digest);
      link.offline = true;
      await open((await vault.read(key: 'health-test-owner'))!);
      await hit('查看家庭健康时间轴');
      await see('无法核实');
      expect(find.textContaining('16.25'), findsNothing);
      return;
    }
    final first = await testAccount(
      repo,
      const String.fromEnvironment('PHONE'),
      '虚构小禾',
    );
    final me = first.profile.yangyangId;
    final api = ApiClient(link);
    final other = await testSession(
      api,
      const String.fromEnvironment('SECOND_PHONE'),
      '虚构小林',
    );
    final uid = other.profile.yangyangId;
    Future<void> timeline(String signed, {String? who}) async {
      await open(signed);
      if (who != null) await fill(0, who);
      await hit('查看家庭健康时间轴');
    }

    Future<List<GrowthCard>> options() async =>
        (await repo.authenticated((a, t) => a.myGrowth(t))).items;
    final children = await options();
    expect(children.length, 2);
    expect(children.first.child, children.last.child);
    final sibling = children.singleWhere((e) => e.entries.isEmpty);
    final subject = children.singleWhere((e) => e.entries.isNotEmpty);
    String label(GrowthCard c) => '${c.child} · ${c.family}';
    Future<void> selectChild() async {
      await see('虚构小禾 ·');
      await hit(label(subject));
      await see('16.25');
    }

    void absent(String text) =>
        expect(find.textContaining(text), findsNothing, reason: text);
    final target = (await repo.authenticated(
      (a, t) => a.healthTimeline(
        HealthSelection(owner: me, target: subject.ticket),
        t,
      ),
    )).localTarget;
    expect(target, isNotEmpty);
    Future<void> record(String owner, String key, String title) async {
      await localVisits(
        owner,
        key,
        () async => true,
        entry: Visit(
          '复诊安排',
          DateTime.now().add(const Duration(days: 3)),
          title,
          '',
          '虚构医院',
          author: owner,
          file: Uint8List.fromList([65]),
          text: true,
        ),
      );
    }

    await record(me, target, '儿童复诊');
    await timeline(me);
    await see('档案 · $me');
    absent('儿童复诊');
    absent('16.25');
    await hit(label(sibling));
    await see('档案 · ${label(sibling)}');
    absent('16.25');
    absent('儿童复诊');
    absent('核对就医附件');
    await selectChild();
    await hit('核对就医附件');
    await hit('查看文档');
    await see('关闭附件');
    expect(find.text('A'), findsOneWidget);
    await hit('关闭附件');
    await t.pageBack();
    await t.pumpAndSettle();
    await see('儿童复诊');
    await hit('预览就诊摘要');
    await see('返回时间轴');
    await see('儿童复诊');
    await see('核对就医附件');
    await see('页内提醒');
    // A local fixture binds the pre-existing person after this marker.
    debugPrint('YY235_BIND');
    for (
      var i = 0;
      i < 90 && find.textContaining('儿童复诊').evaluate().isNotEmpty;
      i++
    ) {
      await t.pump(const Duration(milliseconds: 100));
    }
    absent('儿童复诊');
    absent('核对就医附件');
    absent('页内提醒');
    await timeline(me);
    await selectChild();
    final ref = (await api.transferProfile(
      TransferAction(
        action: 'apply',
        preview: (await api.transfers(other.token)).items
            .singleWhere((r) => r.owner)
            .preview,
        ref: '',
        receipt: '',
      ),
      other.token,
    )).ref;
    await repo.authenticated(
      (a, t) async => a.transferProfile(
        TransferAction(
          action: 'agree',
          preview: (await a.transfers(t)).items
              .singleWhere((r) => !r.owner && r.ref == ref)
              .preview,
          ref: ref,
          receipt: '',
        ),
        t,
      ),
    );
    await see('无法核实');
    absent('16.25');
    await repo.saveSession(other);
    await t.pump();
    await see('时间轴已锁定');
    final revision = IdentityRepository.sessionRevision.value;
    final log = await repo.healthLog(uid, revision, active: () => true);
    await repo.healthLog(
      uid,
      revision,
      active: () => true,
      expected: log.version,
      date: '2025-12-02',
      notes: ['虚构感受', '', ''],
    );
    await record(uid, 'self', '旧版复诊');
    final prior = (await localVisits(uid, 'self', () async => true)).single;
    await localVisits(
      uid,
      'self',
      () async => true,
      entry: Visit(
        '复诊安排',
        DateTime(2025, 12, 4),
        '本人复诊',
        '',
        '虚构医院',
        previous: prior.id,
      ),
    );

    await repo.medication(
      'self',
      '本人',
      revision,
      () => true,
      expected: [],
      name: '虚构药',
      at: DateTime(2025, 12, 3),
    );
    await api.healthProfile(
      HealthRequest(
        owner: uid,
        category: '慢病',
        action: '代记',
        requestId: const Uuid().v4(),
        value: '虚构随访',
      ),
      other.token,
    );
    await timeline(uid);
    for (final label in [
      '16.25',
      '本人复诊',
      '虚构感受',
      '虚构随访',
      '虚构药',
      '登记',
      '预约',
      '发生',
    ]) {
      await see(label);
    }
    absent('儿童复诊');
    await see('旧版复诊');
    await see('更正自 #${prior.id.substring(0, 8)}');
    await hit('预览就诊摘要');
    await see('返回时间轴');
    await see('本人复诊');
    absent('旧版复诊');
    absent('页内提醒');
    absent('核对就医附件');
    await hit('返回时间轴');
    await fill(0, '2025-12-03');
    await see('虚构药');
    absent('16.25');
    await fill(0, '');
    await hit('慢病');
    expect(
      t
          .widget<ChoiceChip>(
            find.ancestor(
              of: find.text('慢病'),
              matching: find.byType(ChoiceChip),
            ),
          )
          .selected,
      isTrue,
    );
    await see('虚构随访');
    absent('虚构感受');
    IdentityRepository.receiptScope.value++;
    await t.pump();
    await see('时间轴已锁定');
    absent('虚构随访');
    Future<void> grant(int minutes) async {
      await api.healthProfile(
        HealthRequest(
          owner: uid,
          category: '慢病',
          action: '授权',
          right: '查看',
          recipient: me,
          minutes: minutes,
        ),
        other.token,
      );
    }

    await grant(10);
    await repo.login(const String.fromEnvironment('PHONE'), testPassword);
    await api.healthProfile(
      HealthRequest(
        owner: uid,
        category: '慢病',
        action: '授权',
        right: '代记',
        recipient: me,
        minutes: 10,
      ),
      other.token,
    );
    await repo.authenticated(
      (a, t) => a.healthProfile(
        HealthRequest(
          owner: uid,
          category: '慢病',
          action: '代记',
          requestId: const Uuid().v4(),
          value: '虚构长辈随访代记',
        ),
        t,
      ),
    );
    await timeline(me, who: uid);
    await see('虚构长辈随访代记');
    await see('记录人 $me');
    absent('虚构药');
    await see('虚构随访');
    await hit('预览就诊摘要');
    await see('返回时间轴');
    absent('本人复诊');
    absent('16.25');
    absent('虚构感受');
    await grant(0);
    await see('无法核实');
    absent('虚构随访');
    absent('就诊摘要');
    absent('虚构长辈随访代记');
    await grant(10);
    link.afterRead = () => grant(0);
    await hit('重试');
    await see('无法核实');
    absent('虚构随访');
    await vault.write(key: 'health-test-owner', value: me);
    await vault.write(
      key: marker,
      value: sha256
          .convert(
            (await vault.read(key: IdentityRepository.sessionKey))!.codeUnits,
          )
          .toString(),
    );
    await Future<void>.delayed(const Duration(seconds: 2));
  });
}

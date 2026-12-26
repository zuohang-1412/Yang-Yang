import 'dart:io';

import 'package:share_plus/share_plus.dart';
import 'package:yangyang/features/health_export.dart';
import 'package:yangyang/features/visit_timeline.dart';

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

import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:yangyang/features/diary.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/child_home.dart';

import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Link extends Transport {
  bool revoked = false, offline = false;

  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) throw const SocketException("offline");
    final result = await super.send(method, path, body: body, token: token);
    if (revoked && path.endsWith('/managed-children')) return {'items': []};
    if (path.endsWith('/managed-children') &&
        (result['items'] as List).isNotEmpty) {
      final original = (result['items'] as List).first as Map<String, dynamic>;
      return {
        'items': [
          original,
          {
            ...original,
            'familyId': 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
            'familyName': '虚构另一家',
          },
        ],
      };
    }
    return result;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('本人和代管就诊、附件、相册、冷启、换家与撤权', (t) async {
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
    Future<void> hit(String label, {bool revokeOnTap = false}) async {
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
      await t.pump(const Duration(milliseconds: 170));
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
      await t.ensureVisible(f.last);
      await t.pumpAndSettle();
      // Revoke only after scrolling, so the periodic refresh cannot
      // remove the button before the confirmation under test.
      if (revokeOnTap) link.revoked = true;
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

    const cold = bool.fromEnvironment('READ_BACK');
    const marker = 'visit-session-check';
    if (!cold) {
      await testAccount(repo, const String.fromEnvironment('PHONE'), '虚构小禾');
      await repo.authenticated((api, token) async {
        if ((await api.myGrowth(token)).items.isEmpty) {
          await api.confirmSoloChild(
            ConfirmedChild(
              requestId: const Uuid().v4(),
              nickname: '豆豆',
              parentRole: 'mother',
              guardianConsent: true,
            ),
            token,
          );
        }
      });
    }
    final digest = sha256
        .convert(
          (await vault.read(key: IdentityRepository.sessionKey))!.codeUnits,
        )
        .toString();
    if (cold) {
      expect(await vault.read(key: marker), digest);
    } else {
      await vault.write(key: marker, value: digest);
    }
    final owner = (await repo.diaryOwner())!;
    if (cold) {
      link.offline = true;
      await t.pumpWidget(MaterialApp(home: VisitTimeline(repo, owner, null)));
      await see('未能核验权限');
      expect(find.textContaining('98.60'), findsNothing);
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
      link.offline = false;
    }
    final children = await repo.letterChildren(
      owner,
      IdentityRepository.sessionRevision.value,
    );

    final alternate = children.singleWhere((c) => c.label.contains('虚构另一家'));
    final child = children.singleWhere((c) => !c.label.contains('虚构另一家'));
    File? sent;
    late ShareParams metadata;
    late String fileBody;
    late int fileCount;
    int deliveries = 0;
    String expected = '';
    healthDelivery = (params) async {
      deliveries++;
      metadata = params;
      final f = sent = File(params.files!.single.path);
      fileBody = await f.readAsString();
      fileCount = await f.parent.list().length;
      return const ShareResult('', ShareResultStatus.dismissed);
    };
    addTearDown(() => healthDelivery = null);
    Future<void> preview(String category, String detail) async {
      await hit('健康摘要导出');
      await hit('预览摘要');
      await see('所选日期与类别没有记录');
      await hit(category);
      if (category == '体温') {
        final start = find.byType(TextField).first;
        final today = t.widget<TextField>(start).controller!.text;
        await t.enterText(start, '2026-02-29');
        await hit('预览摘要');
        await see('开始日不能晚于结束日');
        await t.enterText(start, today);
      }

      await hit('预览摘要');
      await see('确认导出');
      expected = t
          .widget<Text>(find.byKey(const ValueKey('health-preview')))
          .data!;
      final row = (jsonDecode(expected) as List).single as Map;
      expect(row['内容'], detail);
      expect(row['来源'], '虚构纸本');
      expect(row['类别'], category);
      if (category == '体温') expect(row['单位'], '℉');
      expect(row.keys.toSet(), {
        '类别',
        '发生时间',
        '内容',
        '来源',
        '录入时间',
        if (category == '体温') '单位' else '版本',
      });
      for (final s in [
        owner,
        child.label,
        '普通同日合影',
        '虚构门诊文档正文',
        category == '体温' ? '虚构检查' : '98.60',
      ]) {
        expect(expected, isNot(contains(s)));
      }
    }

    Future<void> deliver() async {
      final before = deliveries;
      await hit('确认导出');
      await see('已取消导出');
      expect(deliveries, before + 1);
      final params = metadata;
      expect(params.title, isNull);
      expect(params.subject, isNull);
      expect(params.text, isNull);
      expect(params.fileNameOverrides, isNull);
      final f = sent!;
      expect(
        f.uri.pathSegments.last,
        matches(RegExp(r'^item-[a-f0-9-]{36}\.json$')),
      );
      expect(fileBody, expected);
      expect(fileCount, 1);

      expect(await sent!.parent.exists(), isFalse);
      await hit('返回时间线');
    }

    const png =
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';
    const channel = MethodChannel('yangyang/reminders');
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'visitText') {
        return Uint8List.fromList(utf8.encode('虚构门诊文档正文'));
      }
      if (call.method == 'journalPhoto') return base64Decode(png);
      return null;
    });
    addTearDown(
      () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    Future<void> enter(String detail) async {
      await t.enterText(find.byType(TextField).at(1), detail);
      await t.enterText(find.byType(TextField).at(2), '虚构纸本');
      await t.pumpAndSettle();
    }

    Future<void> home() async {
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(home: ChildHomePage(repo, owner, records: true)),
        ),
      );
      await t.pumpAndSettle();
    }

    if (!cold) {
      await diaryRows(
        owner,
        appendActive: () => true,
        append: {
          'author': owner,
          'kind': '时光日记',
          'subject': '自己',
          'body': '普通同日合影',
          'time': DateTime.now().toIso8601String(),
          'photo': png,
        },
      );
    }
    await home();
    await hit('本人 · 症状与就诊');
    await see('仅当前账号');
    if (!cold) {
      await hit('体温');
      await hit('℉');
      await enter('98.60');
      await hit('保存记录');
    }
    await see('98.60 ℉');
    await preview('体温', '98.60');
    await deliver();
    expect(find.textContaining('虚构检查'), findsNothing);
    await t.pageBack();
    await t.pumpAndSettle();
    await hit(child.label);
    await hit('症状与就诊时间线');
    await see('仅当前账号');
    expect(find.textContaining('98.60'), findsNothing);
    if (!cold) {
      await hit('检查单');
      await enter('虚构检查');
      await hit('报告图片');
      await see('移除图片');
      await hit('保存记录');
      await see('查看图片');
      await hit('更正');
      await see('原附件仅在旧版');
      await enter('虚构检查更正');
      await hit('文档 TXT');
      await see('移除文档');
      await hit('保存更正');
    }
    await see('虚构检查更正');
    await see('旧版 · 已更正');
    await preview('检查单', '虚构检查更正');
    await deliver();
    expect(find.textContaining('普通同日合影'), findsNothing);
    await hit('查看图片');
    await see('关闭附件');
    expect(find.byType(RawImage), findsWidgets);
    await hit('关闭附件');
    await hit('查看文档');
    await see('虚构门诊文档正文');
    await hit('关闭附件');
    await preview('检查单', '虚构检查更正');
    IdentityRepository.receiptScope.value++;
    await t.pumpAndSettle();
    expect(find.textContaining('虚构门诊'), findsNothing);
    expect(find.textContaining('虚构检查'), findsNothing);
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpAndSettle();
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: const MaterialApp(
          home: Scaffold(body: Diary(initialView: DiaryView.history)),
        ),
      ),
    );
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 1));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('按分类'));
    await t.pumpAndSettle();
    await hit('相册');
    final photo = (await diaryRows(owner))
        .singleWhere((r) => r['photo'] != null);
    expect(photo['body'], '普通同日合影');
    final tile = find.byKey(ValueKey("album-${photo['id']}"));
    await t.pumpAndSettle();
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is GestureDetector &&
            w.key is ValueKey<String> &&
            (w.key as ValueKey<String>).value.startsWith('album-'),
      ),
      findsOneWidget,
    );
    await t.tap(tile);
    await t.pumpAndSettle();
    await see('普通同日合影');
    expect(find.textContaining('虚构检查'), findsNothing);
    expect((await diaryRows(owner)).where((r) => r['photo'] != null).length, 1);
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpAndSettle();
    await home();
    await hit(alternate.label);
    await hit('症状与就诊时间线');
    await see('时间线 · 0 条');
    expect(find.textContaining('虚构检查'), findsNothing);
    await hit('健康摘要导出');
    await hit('检查单');
    await hit('预览摘要');
    await see('所选日期与类别没有记录');
    await t.pageBack();
    await t.pumpAndSettle();
    await hit(child.label);
    await hit('症状与就诊时间线');
    await preview('检查单', '虚构检查更正');
    await hit('确认导出', revokeOnTap: true);
    expect(deliveries, 2);
    await see('未能核验权限');
    expect(find.textContaining('虚构检查'), findsNothing);
    expect(find.textContaining('虚构门诊'), findsNothing);
    expect(find.text('关闭附件'), findsNothing);
    link.revoked = false;
    await t.pageBack();
    await t.pumpAndSettle();
    await hit('症状与就诊时间线');
    await hit(cold ? '查看文档' : '查看图片');
    await see('关闭附件');
    link.revoked = true;
    await see('未能核验权限');
    expect(find.text('关闭附件'), findsNothing);
    expect(find.textContaining('虚构门诊'), findsNothing);
    if (cold) {
      await repo.signOut();
      await testAccount(
        repo,
        const String.fromEnvironment('SECOND_PHONE'),
        '虚构阿青',
      );
      final other = (await repo.diaryOwner())!;
      expect(other, isNot(owner));
      await t.pumpWidget(
        MaterialApp(home: ChildHomePage(repo, other, records: true)),
      );
      await hit('本人 · 症状与就诊');
      await see('时间线 · 0 条');
      expect(find.textContaining('98.60'), findsNothing);
    }
  });
}

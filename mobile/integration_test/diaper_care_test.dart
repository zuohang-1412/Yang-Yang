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
import 'package:yangyang/features/child_home.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Link extends Transport {
  bool revoked = false;

  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    final result = await super.send(method, path, body: body, token: token);
    if (revoked && path.endsWith('/managed-children')) return {'items': []};
    return result;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('按孩子保存护理，混合扣片一次，冷启核权回读', (t) async {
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
      await t.ensureVisible(f.last);
      await t.pumpAndSettle();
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
    const marker = 'care-session-check';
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
        final family = (await api.myFamilies(token)).items.single;
        if (family.children.length == 1) {
          await api.confirmFamilyChild(
            ConfirmedFamilyChild(
              familyId: family.familyId,
              rosterVersion: family.rosterVersion,
              requestId: const Uuid().v4(),
              nickname: '小麦',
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
    final children = await repo.letterChildren(
      owner,
      IdentityRepository.sessionRevision.value,
    );
    if (!cold) {
      await localInventory(
        owner,
        () async => true,
        add: {
          'id': 'sample',
          'name': '纸尿裤',
          'location': '柜',
          'quantity': 2,
          'unit': '片',
        },
      );
    }
    await t.pumpWidget(
      MaterialApp(home: ChildHomePage(repo, owner, records: true)),
    );
    Future<void> open(String name) async {
      await hit(children.singleWhere((c) => c.label.contains(name)).label);
      await hit('换尿布与护理');
      await see('仅本人本机');
    }

    await open('豆豆');
    if (!cold) {
      await hit('混合');
      await hit('纸尿裤 · 柜 · 未分批 · 剩 2 片');
      await hit('确认更换并扣 1 片');
      await see('更换 1 次 · 共 1 条记录');
      await hit('湿');
      await hit('确认更换，不扣库存');
      await see('更换 2 次 · 共 2 条记录');
      await hit('洗澡');
      await hit('保存护理');
      await see('共 3 条记录');
      await hit('抚触');
      await hit('保存护理');
      await see('共 4 条记录');
      await hit('自定义');
      await t.enterText(find.byType(TextField).last, '剪指甲');
      const channel = MethodChannel('yangyang/reminders');
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async => call.method == 'journalPhoto'
            ? base64Decode(
                'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
              )
            : null,
      );
      await hit('添加照片（可选，仅存本机缩略图）');
      await see('移除照片');
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
      await hit('保存护理');
    }
    await see('更换 2 次 · 共 5 条记录');
    await see('剪指甲');
    expect(
      (await localInventory(owner, () async => true)).items.single['quantity'],
      1,
    );
    await hit('查看照片');
    await see('收起');
    expect(find.byType(Image), findsWidgets);
    await t.pageBack();
    await t.pumpAndSettle();
    await open('小麦');
    await see('更换 0 次 · 共 0 条记录');
    expect(find.text('剪指甲'), findsNothing);
    expect(find.byType(Image), findsNothing);
    await t.pageBack();
    await t.pumpAndSettle();
    await open('豆豆');
    await hit('查看照片');
    await see('收起');
    link.revoked = true;
    await hit('确认更换，不扣库存');
    await see('未能核验代管权限');
    expect(find.byType(Image), findsNothing);
    expect(find.text('剪指甲'), findsNothing);
    if (!cold) debugPrint('CARE_READY');
  });
}

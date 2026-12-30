import 'dart:convert';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:yangyang/features/diary_store.dart';

import 'accounts.dart';

import 'dart:io';

import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Link extends Transport {
  List<String> members = [];
  int roster = 1;
  bool offline = false;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) {
    if (offline) throw const ApiFailure('network');
    if (path == '/v1/families' && members.isNotEmpty) {
      return Future.value({
        'items': [
          {
            'familyId': 'fixture',
            'name': '家',
            'members': [
              for (final id in members)
                {
                  'profile': {'yangyangId': id, 'nickname': '禾'},
                  'relation': 'partner',
                },
            ],
            'rosterVersion': roster,
            'children': [],
          },
        ],
      });
    }
    return super.send(method, path, body: body, token: token);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('个人护理与配方', (t) async {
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
      await t.pumpAndSettle();
      await t.pump(const Duration(milliseconds: 400));
      final f = label.startsWith('记已购 ')
          ? find.byKey(ValueKey(label))
          : find.text(label);
      for (var i = 0; i < 240 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(f, findsWidgets, reason: label);
      await Scrollable.ensureVisible(t.element(f.last), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(f.last);
      await t.pumpAndSettle();
    }

    const fixture = String.fromEnvironment('FIXTURE', defaultValue: '0');
    final base = Platform.isAndroid
        ? '13900347${fixture}1'
        : '13900347${fixture}2';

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

    Future<void> open(int? account) async {
      if (account != null) {
        await t.pumpWidget(const SizedBox.shrink());
        await t.pumpAndSettle();
        await repo.signOut();
        await testAccount(repo, '$base$account', '小树');
      }
      link.offline = true;
      await t.pumpWidget(
        UncontrolledProviderScope(container: c, child: const YangYangApp()),
      );
      await t.pumpAndSettle();

      link.offline = false;
      await hit('重新连接');
      await hit('待办');

      await hit('按位置找物品');
      await see('登记物品');
      await hit('汇总补货建议');
      await hit('整理成人清单');
      await hit('个人护理与配方');
      await see('保存配方');
    }

    Future<void> input(String label, String value) async {
      final f = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == label,
      );
      await Scrollable.ensureVisible(t.element(f), alignment: 0.5);
      await t.pumpAndSettle();
      await t.enterText(f, value);
      await t.pumpAndSettle();
    }

    const cold = bool.fromEnvironment('READ_BACK');
    await open(cold ? null : 0);

    final owner = (await repo.diaryOwner())!;
    if (!cold) {
      Future<void> add(String name, String version, String label) async {
        await input('商品名', name);
        await input('商品版本', version);
        await input('标签成分', label);
        await input('个人偏好', '虚构偏好');
        await input('使用感受', '虚构感受');
        await input('肤质', '虚构肤质');
        await input('敏感备注', '虚构私路 /tmp/虚构照片.png');
        await hit('保存配方');
      }

      afterCareWrite = () {
        afterCareWrite = null;
        throw StateError('lost');
      };
      await add('云霜', 'A', '水，油');
      await hit('重试原操作');
      await see('已保存');
      await add('星乳', 'A', '香料');
      await see('星乳 · A');
      await add('云霜', 'v1.2', '盐、水');
    }
    await see('新增 盐 · 移除 油');
    await see('虚构感受');
    await see('虚构偏好');
    expect(find.textContaining('移除 香料'), findsNothing);
    if (cold) {
      // 只在测试中模拟已有私人素材，实际代买从重新读取的记录发出。
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder)
          .drawColor(const ui.Color(0xff123456), ui.BlendMode.src);
      final picture = recorder.endRecording();
      final image = await picture.toImage(2, 2);
      final png = base64Encode(
        (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer
            .asUint8List(),
      );
      image.dispose();
      picture.dispose();
      Future<bool> own() async => await repo.diaryOwner() == owner;
      final saved = await careJournal(owner, 'personal', own);
      final rows = saved['rows'] as List;
      expect(rows.length, 3);
      rows.last['photo'] = png;
      rows.last['photoPath'] = '/tmp/虚构照片.png';
      await careJournal(
        owner,
        'personal',
        own,
        next: {...saved, 'revision': saved['revision'] + 1},
      );
      await open(1);
      final peer = (await repo.diaryOwner())!;
      link.members = [owner, peer];
      await see('暂无配方');
      await open(0);
      await input('商品名', '云霜');
      await input('商品版本', 'v1.2');
      await input('标签成分', '不可覆盖');
      await hit('保存配方');
      await see('此版本已存在');
      await hit('编辑 云霜 · v1.2');
      for (final title in ['商品名', '商品版本']) {
        expect(
          t
              .widget<TextField>(
                find.byWidgetPredicate(
                  (w) => w is TextField && w.decoration?.labelText == title,
                ),
              )
              .enabled,
          isFalse,
        );
      }
      await input('使用感受', '虚构感受修改');
      await hit('保存配方');
      await see('虚构感受修改');
      final edited =
          (await careJournal(owner, 'personal', own))['rows'] as List;
      expect(edited.length, 3);
      expect(edited.last['preference'], '虚构偏好');
      expect(edited.last['photoPath'], '/tmp/虚构照片.png');
      expect(edited.first.containsKey('photo'), isFalse);
      expect(edited[1].containsKey('photoPath'), isFalse);
      const label = '代买人秧秧 ID';
      await repo.sharedFreeTime(
        owner,
        peer,
        slot: ('2027-01-02 08:00', '2027-01-02 09:00'),
      );
      await repo.sharedDish(owner, peer, publish: '旧餐测试');
      await repo.trainingInvite(
        owner,
        peer,
        slot: ('2027-01-02 10:00', '2027-01-02 11:00'),
      );
      final many = [for (int i = 0; i < 20; i++) ('云霜', 'v1.$i', i + 1)];
      await repo.sharedCareOrder(owner, peer, items: many);
      await expectLater(
        repo.sharedDish(owner, peer, publish: '甲' * 81),
        throwsFormatException,
      );
      await input(label, peer);

      await hit('代买 云霜 · v1.2');
      await hit('代买 云霜 · v1.2');
      await hit('代买 星乳 · A');
      await hit('代买 云霜 · A');
      await hit('分享代买清单');
      await see('已共享代买清单');
      await hit('分享代买清单');
      await see('已共享代买清单');
      const slot = '[["云霜","v1.2",2],["星乳","A",1],["云霜","A",1]]';
      final scope = jsonEncode(['fixture', link.roster, owner, peer]);
      final key = IdentityRepository.sessionKey.replaceFirst(
        RegExp(r'\.session$'),
        '.careOrder.${sha256.convert(utf8.encode(scope))}',
      );
      expect(await vault.read(key: key), slot);
      expect(
        (await careJournal(owner, 'personal', own))['rows'].last['photo'],
        png,
      );
      await open(1);
      await input(label, owner);
      await hit('查看家人代买');
      await see('家人代买 · 云霜 · v1.2 × 2\n星乳 · A × 1\n云霜 · A × 1');
      expect(await repo.sharedCareOrder(peer, owner), slot);
      expect(
        await repo.sharedFreeTime(peer, owner),
        '2027-01-02 08:00 至 2027-01-02 09:00',
      );
      expect(await repo.sharedDish(peer, owner), '旧餐测试');
      for (final marker in ['虚构肤质', '虚构私路', '虚构偏好', '虚构感受', '虚构照片', '香料']) {
        expect(find.textContaining(marker), findsNothing);
      }
      await expectLater(repo.sharedCareOrder(peer, '非家人'), throwsStateError);
      await expectLater(repo.sharedCareOrder(owner, peer), throwsA(anything));
      link.offline = true;
      await expectLater(
        repo.sharedCareOrder(peer, owner),
        throwsA(isA<ApiFailure>()),
      );
      link.offline = false;
      await vault.write(key: key, value: '[["云霜","A",1,{"note":"虚构私路"}]]');
      await hit('查看家人代买');
      await see('代买信息无效');
      expect(find.textContaining('虚构私路'), findsNothing);
      await vault.write(key: key, value: slot);
      link.roster++;
      await hit('查看家人代买');
      await see('暂无共享代买');
      expect(find.textContaining("云霜"), findsNothing);
      link.roster--;
      await open(0);
      await input(label, peer);
      await hit('撤销代买清单');
      await see('已撤销共享');
      expect(await vault.read(key: key), isNull);
      await open(1);
      await input(label, owner);
      await hit('查看家人代买');
      await see('暂无共享代买');
      expect(
        await repo.trainingInvite(peer, owner),
        '2027-01-02 10:00 至 2027-01-02 11:00',
      );
      expect(
        await repo.sharedFreeTime(peer, owner),
        '2027-01-02 08:00 至 2027-01-02 09:00',
      );
      expect(await repo.sharedDish(peer, owner), '旧餐测试');
      await open(0);
      await see('新增 盐 · 移除 油');
    }
  });
}

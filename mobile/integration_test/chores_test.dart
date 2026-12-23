import 'accounts.dart';

import 'dart:io';

import 'package:uuid/uuid.dart';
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
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('两端轮流买菜', (t) async {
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
      final f = find.text(label);
      for (var i = 0; i < 60 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(f, findsWidgets, reason: label);
      await Scrollable.ensureVisible(t.element(f.last), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(f.last);
      await t.pumpAndSettle();
    }

    const marker = 'chores.137';
    final phase = await vault.read(key: marker) ?? 'start';
    debugPrint('BEGIN=$phase');
    final he = Platform.isAndroid;
    if (phase == 'start') {
      final user = await testAccount(
        repo,
        he ? '13900011111' : '13900011112',
        he ? '小禾' : '阿远',
      );
      if (he) {
        debugPrint('HE_ID=${user.profile.yangyangId}');
      } else {
        await repo.authenticated(
          (api, token) => api.invitePartner(
            PartnerRequest(
              yangyangId: const String.fromEnvironment('HE_ID'),
              requestId: const Uuid().v4(),
              intent: 'new_family',
            ),
            token,
          ),
        );
      }
      await vault.write(key: marker, value: he ? 'send' : 'accept');
      return;
    }
    link.offline = true;
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await t.pumpAndSettle();
    expect(find.textContaining('买菜'), findsNothing);
    link.offline = false;
    await hit('重新连接');
    if (phase == 'send') {
      await repo.authenticated((api, token) async {
        final invite = (await api.myInvitations(token)).items.single;
        await api.acceptPartner(
          InvitationAction(invitationId: invite.invitationId),
          token,
        );
      });
    }
    await hit('待办');
    if (phase == 'send') {
      await hit('添加');
      await t.enterText(find.byType(TextFormField).last, '买菜');
      await hit('保存待办');
    }
    await hit('家庭日程与指派');
    await hit('开启本次指派同步');
    Future<void> see(String text) async {
      for (
        var i = 0;
        i < 80 && find.textContaining(text).evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.textContaining(text), findsWidgets, reason: text);
    }

    await see('刷新指派');
    Future<void> action(String prefix) async {
      await see(prefix);
      await hit(t.widget<Text>(find.textContaining(prefix).first).data!);
    }

    switch (phase) {
      case 'send':
        await hit('买菜');
        await hit('指派负责人');
        await action('发送申请给 阿远');
        await see('待确认 · 阿远');
      case 'accept':
        await hit('接受指派');
        await see('负责人 · 我');
      case 'finish':
        await see('负责人 · 阿远');
        final f = find.byTooltip('完成 · 买菜');
        await Scrollable.ensureVisible(t.element(f), alignment: 0.5);
        await t.pumpAndSettle();
        await t.tap(f);
        await see('完成人 · 我');
      case 'rotate':
        await see('完成人 · 小禾');
        await action('下一轮交给 小禾');
        await see('待确认 · 小禾');
      case 'reverse':
        await hit('接受指派');
        await see('负责人 · 我');
        await see('完成人 · 我');
      case 'check':
        await see('负责人 · 小禾');
        await see('完成人 · 小禾');
      default:
        fail('unknown phase');
    }
    await vault.write(
      key: marker,
      value:
          const {
            'send': 'finish',
            'finish': 'reverse',
            'accept': 'rotate',
            'rotate': 'check',
          }[phase] ??
          'check',
    );
    final rows = await repo.authenticated((api, token) => api.todoBoard(token));
    final first = rows.items.singleWhere((r) => r.incoming != he);
    expect(first.title, '买菜');
    debugPrint(
      'TURN=$phase id=${first.requestId} accepted=${first.accepted} sender=${first.senderMs} peer=${first.recipientMs} count=${rows.items.length}',
    );
  });
}

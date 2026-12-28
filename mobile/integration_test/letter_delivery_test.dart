import 'package:yangyang/api/client.g.dart';

import 'dart:convert';

import 'package:yangyang/features/envelope.dart';
import 'package:file_selector/file_selector.dart';

import 'backup_sample.dart';

import 'package:yangyang/features/reminders.dart' show vault;

import 'package:yangyang/api/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:yangyang/features/account_storage.dart';

import 'package:yangyang/main.dart' as app;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('未来信逐封核对发出，换号接收文字语音视频', (t) async {
    const fixture = int.fromEnvironment('YY_FIXTURE');
    expect(serverRecordsEnabled, isTrue);
    expect(fixture, inInclusiveRange(1000, 9997));
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    Future<void> settle() async {
      await t.pump(const Duration(milliseconds: 350));
      await t.pumpAndSettle();
    }

    Future<void> tap(Finder f) async {
      FocusManager.instance.primaryFocus?.unfocus();
      await settle();
      expect(
        f,
        findsOneWidget,
        reason: t
            .widgetList<Text>(find.byType(Text))
            .map((e) => e.data)
            .join(','),
      );
      await Scrollable.ensureVisible(t.element(f), alignment: 0.5);
      await settle();
      await t.tap(f.hitTestable());
      await settle();
    }

    Future<void> login(int n) async {
      await t.enterText(find.byType(TextField).first, '1390000$n');
      await t.enterText(find.byType(TextField).at(1), 'fictional-test-$n');
      await tap(find.text('登录'));
      expect(find.byTooltip('个人空间'), findsOneWidget);
    }

    Future<void> logout() async {
      await tap(find.text('我的').last);
      await tap(find.text('退出此设备'));
      await tap(find.text('确认退出'));
      expect(find.text('手机号登录'), findsOneWidget);
    }

    Future<void> trust(int n) async {
      final owner = (await accountStorage.diaryOwner())!;
      await accountStorage.authenticatedOwner(owner, (api, token) async {
        final devices = await api.deviceBoard(token);
        if (!devices.here.trusted) {
          expect(devices.canRecover, isTrue);
          final approved = await api.approveDevice(
            DeviceApproval(
              password: 'fictional-test-$n',
              recover: true,
              code: devices.here.code,
            ),
            token,
          );
          expect(approved.trusted, isTrue);
        }
      });
    }

    Future<void> open() async {
      await tap(find.text('时光').last);
      await tap(find.byTooltip('更多时光选项'));
      await tap(find.text('作品分享'));
    }

    final transport = Transport();
    addTearDown(transport.close);
    Future<void> trigger(String action) async {
      expect(Uri.parse(Transport.origin).host, '127.0.0.1');
      await transport.send('POST', '/fixture/$fixture/$action');
    }

    const cold = bool.fromEnvironment('READ_BACK');
    envelopeClock = () => DateTime(2025, 1, cold ? 2 : 1);
    app.main();
    await settle();
    final kid = fixture + 2;

    Future<void> hub() async {
      await open();
      await tap(find.text('未来信封'));
    }

    final files = {
      'wav': base64Decode(
        'UklGRiQBAABXQVZFZm10IBAAAAABAAEAQB8AAEAfAAABAAgAZGF0YQABAAAAAQIDBAUGBwgJCgsMDQ4PEBESExQVFhcYGRobHB0eHyAhIiMkJSYnKCkqKywtLi8wMTIzNDU2Nzg5Ojs8PT4/QEFCQ0RFRkdISUpLTE1OT1BRUlNUVVZXWFlaW1xdXl9gYWJjZGVmZ2hpamtsbW5vcHFyc3R1dnd4eXp7fH1+f4CBgoOEhYaHiImKi4yNjo+QkZKTlJWWl5iZmpucnZ6foKGio6SlpqeoqaqrrK2ur7CxsrO0tba3uLm6u7y9vr/AwcLDxMXGx8jJysvMzc7P0NHS09TV1tfY2drb3N3e3+Dh4uPk5ebn6Onq6+zt7u/w8fLz9PX29/j5+vv8/f7/',
      ),
      'mp4': sampleVideo(),
    };
    envelopePicker = (ext) async =>
        XFile.fromData(files[ext]!, name: 'sample.$ext');

    if (!cold) {
      if (find.byTooltip('个人空间').evaluate().isNotEmpty) await logout();
      await trigger('seed');
      await login(kid);
      await trust(kid);
      await hub();
      for (final type in ['文字', '语音', '视频', '文字']) {
        await tap(find.widgetWithText(ChoiceChip, type));
        await t.enterText(find.byType(TextField).first, '2025-01-02');
        if (type == '文字') {
          await t.enterText(find.byType(TextField).last, '春天的约定');
        }
        await tap(
          type == '文字' ? find.text('保存草稿') : find.textContaining('选择并保存'),
        );
        expect(find.text('$type · 2025-01-02 · 草稿'), findsWidgets);
      }
      return;
    }
    const bell = '有信封到期，请本人核对';
    await tap(find.byTooltip('提醒与免打扰'));
    for (var n = 0; n < 30 && find.text(bell).evaluate().isEmpty; n++) {
      await settle();
    }
    expect(find.text('春天的约定'), findsNothing);
    await tap(find.text(bell));
    expect(find.textContaining('· 到期'), findsNWidgets(4));
    final owner = await accountStorage.diaryOwner();
    Future<List> data() async =>
        jsonDecode((await vault.read(key: 'envelopes.v1.$owner'))!);
    final rows = await data();
    expect(base64Decode(rows[1][1]), files['wav']);
    expect(base64Decode(rows[2][1]), files['mp4']);

    Future<GiftBoard> board() async => accountStorage.authenticatedOwner(
      (await accountStorage.diaryOwner())!,
      (api, t) => api.giftBoard(t),
    );
    expect((await board()).invitations, isEmpty);
    for (int i = 0; i < 4; i++) {
      await tap(find.text('核对内容与收信人').first);
      await tap(find.textContaining('确认 · 我们的小家').first);
      expect((await board()).invitations.length, i);
      await tap(find.text('核对内容与收信人').first);
      await tap(find.textContaining('发出未来信邀请'));
      expect(find.textContaining('待接收'), findsNWidgets(i + 1));
    }
    expect(find.textContaining('有信到期'), findsNothing);
    expect(await envelopesDue(accountStorage, owner!), isFalse);
    expect(find.text('仅清除本机原件'), findsNWidgets(4));
    await tap(find.text('仅清除本机原件').last);
    expect(find.textContaining('待接收'), findsNWidgets(4));
    await tap(find.textContaining('撤回邀请 · ').last);
    await tap(find.byTooltip('刷新信封'));
    expect(find.textContaining('邀请已撤回'), findsOneWidget);
    expect(find.textContaining('有信到期'), findsNothing);
    expect(await envelopesDue(accountStorage, owner), isFalse);
    await t.binding.handlePopRoute();
    await settle();
    await tap(find.byTooltip('返回首页'));
    await logout();
    await login(fixture + 1);
    await trust(fixture + 1);
    await tap(find.byTooltip('个人空间'));
    await tap(find.text('家人选礼'));
    await tap(find.text('我们的小家'));
    for (int i = 0; i < 3; i++) {
      await tap(find.text('预览成长礼').first);
      await tap(find.byType(CheckboxListTile).first);
      await tap(find.text('确认接收 1 件'));
      expect(find.text('已收入本人档案，原件和代管状态不变'), findsOneWidget);
    }
    final copies = (await board()).archives;
    expect(copies.length, 3);
    final values = <String, String>{};
    for (final a in copies) {
      final copy = await accountStorage.authenticatedOwner(
        (await accountStorage.diaryOwner())!,
        (api, t) => api.giftInvite(
          GiftInvite(
            family: a.family,
            recipient: a.recipient,
            ref: a.ref,
            action: 'archive',
          ),
          t,
        ),
      );
      values[copy.pages.single.kind] = copy.pages.single.value;
    }
    expect(values['文字'], '春天的约定');
    expect(base64Decode(values['视频']!), files['mp4']);
    expect(base64Decode(values['语音']!), files['wav']);
    for (int back = 0; back < 2; back++) {
      await t.binding.handlePopRoute();
      await settle();
    }
    await logout();
    await login(kid);
    await trust(kid);
    await hub();
    expect(find.textContaining('已交付'), findsNWidgets(3));
    expect(find.textContaining('邀请已撤回'), findsOneWidget);
    expect(find.textContaining('已读'), findsNothing);
    expect(find.textContaining('到期，请'), findsNothing);
    expect(await envelopesDue(accountStorage, owner), isFalse);
  });
}

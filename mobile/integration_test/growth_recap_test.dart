import 'package:yangyang/features/reminders.dart' show vault;
import 'package:file_selector/file_selector.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/features/goal.dart';
import 'package:yangyang/api/client.g.dart';

import 'dart:convert';

import 'package:yangyang/features/interests.dart';

import 'package:yangyang/api/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:yangyang/features/account_storage.dart';

import 'package:yangyang/main.dart' as app;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('个人成长回顾与作品副本', (t) async {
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
      await t.ensureVisible(f);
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

    Future<void> back() async {
      await t.binding.handlePopRoute();
      await settle();
    }

    final transport = Transport();
    addTearDown(transport.close);
    Future<void> trigger(String action) async {
      expect(Uri.parse(Transport.origin).host, '127.0.0.1');
      await transport.send('POST', '/fixture/$fixture/$action');
    }

    app.main();
    await settle();
    final kid = fixture + 2;

    Future<void> hub() async {
      await open();
      await tap(find.text('兴趣档案'));
    }

    Future<void> leave() async {
      await back();
      await back();
      await logout();
    }

    final files = {
      'wav': base64Decode(
        'UklGRiQBAABXQVZFZm10IBAAAAABAAEAQB8AAEAfAAABAAgAZGF0YQABAAAAAQIDBAUGBwgJCgsMDQ4PEBESExQVFhcYGRobHB0eHyAhIiMkJSYnKCkqKywtLi8wMTIzNDU2Nzg5Ojs8PT4/QEFCQ0RFRkdISUpLTE1OT1BRUlNUVVZXWFlaW1xdXl9gYWJjZGVmZ2hpamtsbW5vcHFyc3R1dnd4eXp7fH1+f4CBgoOEhYaHiImKi4yNjo+QkZKTlJWWl5iZmpucnZ6foKGio6SlpqeoqaqrrK2ur7CxsrO0tba3uLm6u7y9vr/AwcLDxMXGx8jJysvMzc7P0NHS09TV1tfY2drb3N3e3+Dh4uPk5ebn6Onq6+zt7u/w8fLz9PX29/j5+vv8/f7/',
      ),
      'png': base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      ),
    };
    interestPicker = (ext) async {
      final observer =
          find.byType(Interests).evaluate().single as StatefulElement;
      final listener = observer.state as WidgetsBindingObserver;
      listener.didChangeAppLifecycleState(AppLifecycleState.paused);
      listener.didChangeAppLifecycleState(AppLifecycleState.resumed);
      return XFile.fromData(files[ext]!, name: 'sample.$ext');
    };
    final samples = {'原作': '秘密原画', '录音': '秘密练声'};
    int revisionNow() => IdentityRepository.sessionRevision.value;
    int scopeNow() => IdentityRepository.receiptScope.value;
    Future<void> select(String label, int year) async {
      await tap(find.text(label));
      Navigator.of(t.element(find.byType(DatePickerDialog)))
          .pop(DateTime(year, 3, 1));
      await settle();
    }

    const secret = '秘密目标 · 七天 · 进行中';
    const shared = '2024-03-01 · 原作 · 秘密原画\n2026-03-01 · 录音 · 秘密练声';
    if (!const bool.fromEnvironment('READ_BACK')) {
      if (find.byTooltip('个人空间').evaluate().isNotEmpty) await logout();
      await trigger('seed');
      await login(kid);
      await trust(kid);
      final owner = (await accountStorage.diaryOwner())!;
      final old = await accountStorage.personalGoals(
        owner,
        revisionNow(),
        scopeNow(),
      );
      await accountStorage.personalGoals(
        owner,
        revisionNow(),
        scopeNow(),
        previous: old,
        save: [
          const Goal('秘密目标', '练习', '七天', '进行中'),
          const Goal('秘密目标', '练习', '一天', '已暂停'),
        ],
      );
      await hub();
      for (final e in samples.entries) {
        await tap(find.widgetWithText(ChoiceChip, e.key));
        await t.enterText(find.byType(TextField).last, e.value);
        await tap(find.text('保存这一项'));
        expect(find.text(e.value), findsOneWidget);
      }
      await back();
      final key = 'interests.v1.$owner';
      Future<List<dynamic>> entries() async =>
          jsonDecode((await vault.read(key: key))!);
      final legacy = await entries();
      for (final r in legacy) {
        r.remove('id');
      }
      await vault.write(key: key, value: jsonEncode(legacy));
      await tap(find.text('兴趣档案'));
      final before = await entries();
      expect(before.first['id'], isNotNull);
      await tap(find.text('移除').first);
      await tap(find.text('个人成长回顾'));
      expect(find.text('秘密原画'), findsNothing);
      await tap(find.text('返回兴趣档案'));
      await tap(find.text('撤销上次操作'));
      expect(await entries(), before);
      await tap(find.text('个人成长回顾'));
      await select('秘密练声', 2026);
      await select(secret, 2025);
      await select('秘密原画', 2024);
      expect(find.text('秘密目标 · 一天 · 已暂停'), findsOneWidget);
      await tap(find.text('屏蔽练习'));
      expect(find.text('秘密目标 · 一天 · 已暂停'), findsNothing);
      expect(find.text(secret), findsOneWidget);
      return;
    }
    await hub();
    await tap(find.text('个人成长回顾'));
    expect(find.text('恢复练习'), findsOneWidget);
    expect(find.text('秘密目标 · 一天 · 已暂停'), findsNothing);
    double y(String s) => t.getTopLeft(find.text(s)).dy;
    expect(y('秘密原画'), lessThan(y(secret)));
    expect(y(secret), lessThan(y('秘密练声')));
    final me = (await accountStorage.diaryOwner())!;
    final original = await accountStorage.personalGoals(
      me,
      revisionNow(),
      scopeNow(),
    );
    await accountStorage.personalGoals(
      me,
      revisionNow(),
      scopeNow(),
      previous: original,
      save: [
        original.last,
        original.first.edit('秘密目标', '练习', '九天').withStatus('已完成'),
      ],
    );
    await tap(find.text('返回兴趣档案'));
    await tap(find.text('个人成长回顾'));
    expect(find.text('秘密目标 · 九天 · 已完成'), findsOneWidget);
    expect(find.text(secret), findsNothing);
    await tap(find.text('预览作品分享'));
    expect(
      t.widget<TextField>(find.byType(TextField).last).controller!.text,
      shared,
    );
    await tap(find.byType(ListTile).last);
    await tap(find.text('确认分享副本'));
    final owner = (await accountStorage.diaryOwner())!;
    final copy = await accountStorage.authenticatedOwner(
      owner,
      (api, t) async => (await api.interests(t)).sent.single,
    );
    expect(copy.text, shared);
    final reader = copy.reader;
    Future<void> recipient(bool shown) async {
      await leave();
      final n = fixture + (reader.home == '第二个家' ? 3 : 1);
      await login(n);
      await trust(n);
      await hub();
      expect(find.text(shared), shown ? findsOneWidget : findsNothing);
      expect(find.textContaining('秘密目标'), findsNothing);
      await tap(find.text('个人成长回顾'));
      expect(find.text('无法核验本人的成长模式，请在原设备联网重试'), findsOneWidget);
      expect(find.text('恢复练习'), findsNothing);
      expect(find.text(secret), findsNothing);
      await leave();
      await login(kid);
      await trust(kid);
      await hub();
      expect(find.text('秘密原画'), findsOneWidget);
    }

    await recipient(true);
    await tap(find.text('撤回副本'));
    await recipient(false);
    await tap(find.text('个人成长回顾'));
    expect(find.text('秘密目标 · 九天 · 已完成'), findsOneWidget);
    expect(find.text('秘密练声'), findsOneWidget);
    await tap(find.text('返回兴趣档案'));
    await trigger('delay');
    await t.ensureVisible(find.text('个人成长回顾'));
    await t.tap(find.text('个人成长回顾'));
    await t.pump(const Duration(milliseconds: 500));
    IdentityRepository.receiptScope.value++;
    await settle();
    await t.pump(const Duration(seconds: 4));
    expect(find.text('秘密目标 · 九天 · 已完成'), findsNothing);
    expect(find.text('秘密原画'), findsNothing);
  });
}

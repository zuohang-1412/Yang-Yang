import 'package:yangyang/api/client.g.dart';

import 'dart:convert';

import 'package:yangyang/features/interests.dart';
import 'package:share_plus/share_plus.dart';

import 'package:yangyang/api/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:yangyang/features/account_storage.dart';

import 'package:yangyang/main.dart' as app;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('兴趣档案，换号冷启和撤回', (t) async {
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
    List<int>? delivered;
    interestDelivery = (params) async {
      delivered = await params.files!.single.readAsBytes();
      return const ShareResult('test', ShareResultStatus.success);
    };
    final samples = {
      '书摘': '虚构书摘',
      '课程链接': 'https://example.org/lesson',
      '原作': '秘密原画',
      '录音': '秘密练声',
      '阶段回顾': '春季回顾',
    };
    Future<void> share(String text) async {
      await tap(find.text('选入家庭精选').at(2));
      await t.enterText(find.byType(TextField).last, text);
      await tap(find.byType(ListTile).last);
      await tap(find.text('确认分享副本'));
    }

    if (!const bool.fromEnvironment('READ_BACK')) {
      if (find.byTooltip('个人空间').evaluate().isNotEmpty) await logout();
      await trigger('seed');
      await login(kid);
      await trust(kid);
      await hub();
      for (final e in samples.entries) {
        await tap(find.widgetWithText(ChoiceChip, e.key));
        await t.enterText(find.byType(TextField).last, e.value);
        await tap(find.text('保存这一项'));
        expect(
          find.text('${samples.keys.toList().indexOf(e.key) + 1} · ${e.key}'),
          findsOneWidget,
          reason: t
              .widgetList<Text>(find.byType(Text))
              .map((x) => x.data)
              .join(','),
        );
        expect(find.text(e.value), findsOneWidget);
      }
      await tap(find.text('上移').last);
      expect(find.text('4 · 阶段回顾'), findsOneWidget);
      await tap(find.text('撤销上次操作'));
      expect(find.text('4 · 录音'), findsOneWidget);
      await tap(find.text('移除').at(3));
      expect(find.text('秘密练声'), findsNothing);
      await tap(find.text('撤销上次操作'));
      await tap(find.text('上移').first);
      expect(find.text('1 · 课程链接'), findsOneWidget);
      return;
    }
    await hub();
    expect(find.text('1 · 课程链接'), findsOneWidget);
    for (final s in samples.values) {
      expect(find.text(s), findsOneWidget);
    }
    var i = 0;
    for (final s in [
      samples.values.elementAt(1),
      samples.values.first,
      ...samples.values.skip(2),
    ]) {
      await tap(find.text('单项导出').at(i));
      expect(
        delivered,
        i == 2
            ? files['png']
            : i == 3
            ? files['wav']
            : utf8.encode(s),
      );
      i++;
    }
    await share('虚构精选');
    final owner = (await accountStorage.diaryOwner())!;
    final reader = await accountStorage.authenticatedOwner(
      owner,
      (api, t) async => (await api.interests(t)).sent.single.reader,
    );
    Future<void> recipient(bool shown) async {
      await leave();
      final n = fixture + (reader.home == '第二个家' ? 3 : 1);
      await login(n);
      await trust(n);
      await hub();
      expect(find.text('虚构精选'), shown ? findsOneWidget : findsNothing);
      for (final s in samples.values) {
        expect(find.text(s), findsNothing);
      }
      expect(find.text('单项导出'), findsNothing);
      await leave();
      await login(kid);
      await trust(kid);
      await hub();
      expect(find.text('秘密原画'), findsOneWidget);
    }

    await recipient(true);
    await tap(find.text('撤回副本'));
    await recipient(false);
    await share('虚构精选');
    await trigger('expire');
    await recipient(false);
  });
}

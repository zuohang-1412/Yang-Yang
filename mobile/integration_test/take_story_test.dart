import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:yangyang/features/take_story.dart';
import 'package:yangyang/features/story_package.dart';

import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';

import 'package:yangyang/features/family_gift.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/account_storage.dart';

import 'package:yangyang/main.dart' as app;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('本人读书作品与独立副本跨端核验', (t) async {
    const fixture = int.fromEnvironment('YY_FIXTURE');
    expect(serverRecordsEnabled, isTrue);
    expect(fixture, inInclusiveRange(1000, 9996));
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    Future<void> settle() async {
      await t.pump(const Duration(milliseconds: 350));
      await t.pumpAndSettle();
      for (int i = 0; i < 50 && find.text('正在核对…').evaluate().isNotEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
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
      final chip = find.ancestor(of: f, matching: find.byType(ChoiceChip));
      if (chip.evaluate().length == 1) f = chip;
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

    final picture = ui.PictureRecorder();
    final canvas = ui.Canvas(picture);
    canvas.drawColor(const Color(0xffbeddff), ui.BlendMode.src);
    canvas.drawCircle(
      const Offset(35, 32),
      21,
      Paint()..color = const Color(0xffffcf40),
    );
    canvas.drawRect(
      const Rect.fromLTWH(0, 80, 128, 48),
      Paint()..color = const Color(0xff62b768),
    );
    final drawing = await picture.endRecording().toImage(128, 128);
    final png = (await drawing.toByteData(format: ui.ImageByteFormat.png))!
        .buffer
        .asUint8List();
    giftPicker = (kind) async => XFile.fromData(png);
    addTearDown(() => giftPicker = null);
    const cold = bool.fromEnvironment('READ_BACK');
    Future<void> open() async {
      await tap(find.byTooltip('个人空间'));
      await tap(find.text('家人选礼'));
      await tap(find.text('我们的小家'));
    }

    Future<void> change(int n) async {
      await back();
      await back();
      await logout();
      await login(n);
      await trust(n);
      await open();
    }

    Future<void> send() async {
      await tap(find.text('预览回忆录'));
      await tap(find.text('确认选礼'));
      await tap(find.text('发送成长礼邀请'));
      expect(find.text('撤回邀请'), findsOneWidget);
    }

    final peer = find.textContaining('送给家人${fixture + 1} ·').last;
    if (!cold) {
      if (find.byTooltip('个人空间').evaluate().isNotEmpty) await logout();
      await trigger('seed');
      await login(fixture);
      await trust(fixture);
      await open();
      await tap(peer);
      await tap(find.text('家书'));
      await t.enterText(find.byType(TextField).last, '愿你自在成长');
      await tap(find.text('登记原作'));
      await tap(find.text('同意转交'));
      await tap(find.text('选入家书'));
      await tap(find.widgetWithText(ChoiceChip, '影像'));
      await tap(find.text('选择原创照片'));
      await tap(find.text('同意转交'));
      await tap(find.text('单独同意导出影像'));
      expect(find.text('撤销影像导出许可'), findsOneWidget);
      await tap(find.text('选入影像'));
      await tap(find.text('保存草稿'));
      expect(find.text('撤回邀请'), findsNothing);
      await send();
      await change(fixture + 1);
      await tap(find.text('预览成长礼'));
      expect(find.text('愿你自在成长'), findsOneWidget);
      final image = t.widget<Image>(find.byType(Image).last);
      expect((image.image as MemoryImage).bytes, png);
      expect(find.text('无法预览画面'), findsNothing);

      await tap(find.text('接收影像'));
      await tap(find.text('接收家书'));
      await tap(find.text('确认接收 2 件'));
      expect(find.text('已收入本人档案，原件和代管状态不变'), findsOneWidget);
      await transport.send('POST', '/other/$fixture/revoke');
    } else {
      await open();
    }
    expect(find.text('预览成长礼'), findsNothing);
    await tap(find.textContaining('本人档案 · 成年'));
    expect(find.text('愿你自在成长'), findsOneWidget);
    expect(
      (t.widget<Image>(find.byType(Image).last).image as MemoryImage).bytes,
      png,
    );
    expect(find.textContaining('记录人 家人$fixture'), findsNWidgets(2));
    expect(find.textContaining('来源 我们的小家'), findsNWidgets(2));
    expect(find.textContaining('创作者 家人$fixture'), findsNWidgets(2));

    await back();
    final other = Platform.isAndroid ? fixture + 10 : fixture - 10;
    if (!cold) {
      await back();
      for (final title in ['未选秘密', '星空笔记$fixture']) {
        await tap(find.byTooltip('新建'));
        await tap(find.text('日记'));
        await tap(find.text('记为读书笔记'));
        for (final e in {
          'entryTitle': title,
          'entryBody': '正文$title',
        }.entries) {
          final f = find.byKey(ValueKey(e.key));
          await t.ensureVisible(f);
          await t.enterText(f, e.value);
        }
        await tap(find.text('保存'));
      }
      await tap(find.text("首页"));
      await tap(find.byTooltip('个人空间'));
    }
    await tap(find.text('带走自己的故事'));
    addTearDown(() {
      storyDestination = null;
      storyPicker = null;
    });
    Future<void> choose() async {
      expect(find.textContaining('只看旧礼'), findsNothing);
      expect(find.text('已接收副本 · 家书'), findsNothing);
      await tap(find.text('本人作品 · 星空笔记$fixture'));
      await tap(find.text('已接收副本 · 影像'));
      await tap(find.text('预览导出清单'));
      expect(find.text('正文星空笔记$fixture'), findsOneWidget);
      expect(find.textContaining('未选秘密'), findsNothing);
      expect(find.textContaining('愿你自在成长'), findsNothing);
    }

    void verify(Uint8List bytes, int sender, Uint8List original) {
      final items = readStory(bytes);
      expect(items.length, 2);
      expect(items.first.author, '家人${sender + 1}');
      expect(items.first.title, '星空笔记$sender');
      expect(items.first.bytes, utf8.encode('正文星空笔记$sender'));
      expect(items.last.author, '家人$sender');
      expect(items.last.source, startsWith('我们的小家'));
      expect(items.last.bytes, original);
      for (final i in items) {
        expect(
          i.date,
          startsWith(DateTime.now().toIso8601String().substring(0, 10)),
        );
      }
    }

    if (!cold) {
      File? seen;
      storyDestination = (file) async {
        seen = file;
        throw const FileSystemException();
      };
      await choose();
      await tap(find.text('取消导出'));
      expect(seen, isNull);
      await choose();
      await transport.send('POST', '/other/$fixture/revokeExport');
      await tap(find.text('确认导出 2 件'));
      expect(seen, isNull);
      expect(find.textContaining('授权变化'), findsOneWidget);
      await tap(find.text('刷新可选作品'));
      expect(find.text('已接收副本 · 影像'), findsNothing);
      late Uint8List single;
      storyDestination = (file) async {
        single = await file.readAsBytes();
      };
      await tap(find.text('本人作品 · 星空笔记$fixture'));
      await tap(find.text('预览导出清单'));
      await tap(find.text('确认导出 1 件'));
      expect(readStory(single).single.bytes, utf8.encode('正文星空笔记$fixture'));
      await transport.send('POST', '/other/$fixture/allowExport');
      await tap(find.text('刷新可选作品'));
      storyDestination = (file) async {
        seen = file;
        throw const FileSystemException();
      };
      await choose();
      await tap(find.text('确认导出 2 件'));
      expect(await seen!.exists(), isFalse);
      await tap(find.text('刷新可选作品'));
      await choose();
      late Uint8List exported;
      storyDestination = (file) async {
        seen = file;
        exported = await file.readAsBytes();
      };
      await tap(find.text('确认导出 2 件'));
      for (int i = 0; i < 50 && find.text('正在核对…').evaluate().isNotEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      verify(exported, fixture, png);
      await transport.send(
        'POST',
        '/package/$fixture',
        body: {'data': base64Encode(exported), 'original': base64Encode(png)},
      );
      expect(
        find.textContaining('请在目标设备'),
        findsOneWidget,
        reason: t
            .widgetList<Text>(find.byType(Text))
            .map((e) => e.data)
            .join(','),
      );
      expect(await seen!.exists(), isFalse);
    } else {
      final incoming = await transport.send('GET', '/package/$other');
      final bytes = base64Decode(incoming['data']);
      final original = base64Decode(incoming['original']);
      verify(bytes, other, original);
      final files = storyFiles(readStory(bytes));
      for (final data in [
        packStory({...files}..remove('1.txt')),
        packStory({
          ...files,
          '1.txt': [1],
        }),
        bytes,
      ]) {
        storyPicker = () async => XFile.fromData(data);
        await tap(find.text('打开故事包'));
        if (data != bytes) {
          expect(find.textContaining('缺件或损坏'), findsOneWidget);
        } else {
          expect(find.text('已核对 2 件原件及清单'), findsOneWidget);
          expect(find.text('正文星空笔记$other'), findsOneWidget);
          expect(
            (t.widget<Image>(find.byType(Image).last).image as MemoryImage)
                .bytes,
            original,
          );
        }
      }
    }
    await back();
    await tap(find.text('家人选礼'));
    expect(find.text('我们的小家'), findsOneWidget);
    expect(find.textContaining('本人档案 · 成年'), findsOneWidget);
  });
}

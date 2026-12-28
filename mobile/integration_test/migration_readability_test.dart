import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/features/take_story.dart';
import 'package:yangyang/features/story_package.dart';

import 'accounts.dart';
import 'backup_sample.dart';

class _Network extends Transport {
  bool offline = false;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) {
    if (offline) throw const ApiFailure('network');
    return super.send(method, path, body: body, token: token);
  }
}

Uint8List clickSample() {
  final data = Uint8List(16044);
  final b = ByteData.sublistView(data);
  void tag(int at, String s) => data.setAll(at, ascii.encode(s));
  void word(int at, int n) => b.setUint32(at, n, Endian.little);
  void small(int at, int n) => b.setUint16(at, n, Endian.little);
  tag(0, 'RIFF');
  word(4, data.length - 8);
  tag(8, 'WAVEfmt ');
  word(16, 16);
  small(20, 1);
  small(22, 1);
  word(24, 16000);
  word(28, 16000);
  small(32, 1);
  small(34, 8);
  tag(36, 'data');
  word(40, 16000);
  data.fillRange(44, data.length, 128);
  for (int n = 200; n < 16000; n += 5000) {
    data.fillRange(n, n + 25, 165);
  }
  return data;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('本人可读副本与空白会话离线试读', (t) async {
    const n = int.fromEnvironment('YY_FIXTURE');
    const other = int.fromEnvironment('YY_OTHER');
    const cold = bool.fromEnvironment('READ_BACK');
    expect(n, inInclusiveRange(1000, 9999));
    expect(Uri.parse(Transport.origin).host, '127.0.0.1');
    final network = _Network();
    final api = ApiClient(network);
    addTearDown(() {
      network.close();
      originalPicker = null;
      storyPicker = null;
      storyDestination = null;
    });
    IdentityRepository identity(String name) => IdentityRepository(
      api,
      FlutterSecureStorage(
        aOptions: AndroidOptions(storageNamespace: name),
        iOptions: IOSOptions(
          accountName: name,
          accessibility: KeychainAccessibility.unlocked_this_device,
        ),
      ),
    );
    final me = identity('migration$n');
    Future<void> mount(IdentityRepository repo) async {
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
      await t.pumpWidget(
        ProviderScope(
          overrides: [identityProvider.overrideWithValue(repo)],
          child: const YangYangApp(),
        ),
      );
    }

    Future<void> wait(Finder f) async {
      for (int i = 0; i < 160 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(
        f,
        findsWidgets,
        reason: t
            .widgetList<Text>(find.byType(Text))
            .map((e) => e.data)
            .take(18)
            .join('/'),
      );
    }

    Future<void> tap(Finder f) async {
      await wait(f);
      await Scrollable.ensureVisible(t.element(f.first), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(f.first);
      await t.pumpAndSettle();
      for (int i = 0; i < 80 && find.text('正在核对…').evaluate().isNotEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
    }

    Future<void> hit(String label) async {
      debugPrint(label);
      await tap(find.text(label));
    }

    if (!cold) {
      final user = await testAccount(me, '139000${n}1', '星禾$n');
      final id = user.profile.yangyangId;
      await me.authenticatedOwner(
        id,
        (api, token) => api.writePrivateRecords(
          RecordChanges(
            importing: false,
            items: [
              RecordUpdate(
                record: const Uuid().v4(),
                kind: 'diary',
                version: 0,
                payload: jsonEncode({
                  'author': id,
                  'kind': '日记',
                  'subject': '自己',
                  'title': '风车$n',
                  'body': '蓝色的风车$n',
                  'time': '2026-12-28T10:00:00',
                }),
              ),
            ],
          ),
          token,
        ),
      );
    }
    await mount(me);
    await tap(find.byTooltip('个人空间'));
    await hit('带走自己的故事');
    if (!cold) {
      for (int i = 0; i < 2; i++) {
        await hit('本人作品 · 风车$n');
        await hit('预览导出清单');
        await hit('创建本人迁机链接');
      }
      expect(find.text('撤回此链接'), findsNWidgets(2));
      await hit('撤回此链接');
      expect(find.text('撤回此链接'), findsOneWidget);
      await hit('本人作品 · 风车$n');
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder).drawColor(const Color(0xffe67e32), ui.BlendMode.src);
      final picture = await recorder.endRecording().toImage(32, 32);
      final png = (await picture.toByteData(format: ui.ImageByteFormat.png))!
          .buffer
          .asUint8List();
      picture.dispose();
      final media = {'png': png, 'wav': clickSample(), 'mp4': sampleVideo()};
      final dir = await Directory.systemTemp.createTemp();
      addTearDown(() => dir.delete(recursive: true));
      for (final entry in media.entries) {
        final file = await File('${dir.path}/自选.${entry.key}')
            .writeAsBytes(entry.value);
        originalPicker = () async => XFile(file.path);
        await hit('选择本人原件');
        await wait(find.textContaining('已选入 本人原件'));
      }
      await hit('预览导出清单');
      Uint8List? output;
      storyDestination = (file) async {
        output = await file.readAsBytes();
      };
      await hit('确认导出 4 件');
      await wait(find.textContaining('请在目标设备'));
      final items = readStory(output!);
      for (final item in items.skip(1)) {
        expect(item.bytes, media[item.ext]);
      }
      await network.send(
        'POST',
        '/package/$n',
        body: {'data': base64Encode(output!), 'original': base64Encode(png)},
      );
    } else {
      await wait(find.text('撤回此链接'));
      expect(find.textContaining('已撤回'), findsOneWidget);
      final receiver = identity('receive$n');
      final signed = await receiver.login('139000${n}1', testPassword);
      final owner = signed.profile.yangyangId;
      final device = await receiver.authenticatedOwner(
        owner,
        (api, token) => api.deviceBoard(token),
      );
      await me.authenticatedOwner(
        owner,
        (api, token) => api.approveDevice(
          DeviceApproval(
            password: testPassword,
            recover: false,
            code: device.here.code,
          ),
          token,
        ),
      );
      await mount(receiver);
      await tap(find.byTooltip('个人空间'));
      await hit('带走自己的故事');
      await wait(find.text('接收此链接'));
      expect(find.text('接收此链接'), findsOneWidget);
      expect(find.textContaining('已撤回'), findsOneWidget);
      await hit('接收此链接');
      await wait(find.text('蓝色的风车$n'));
      await hit('关闭故事包');
      await hit('重新核对原件');
      await wait(find.text('蓝色的风车$n'));
      await hit('关闭故事包');
      final stranger = identity('stranger$n');
      await testAccount(stranger, '139000${n}2', '小舟$n');
      await mount(stranger);
      await tap(find.byTooltip('个人空间'));
      await hit('带走自己的故事');
      await wait(find.text('暂无可导出的作品或副本'));
      expect(find.textContaining('风车$n'), findsNothing);
      expect(find.textContaining('已撤回'), findsNothing);
      final incoming = await network.send('GET', '/package/$other');
      final bytes = base64Decode(incoming['data']);
      final items = readStory(bytes);
      expect(items[1].bytes, base64Decode(incoming['original']));
      expect(items[2].bytes, clickSample());
      expect(items[3].bytes, sampleVideo());
      network.offline = true;
      await mount(identity('blank$n'));
      await hit('离线试读故事包');
      expect(find.textContaining('风车$n'), findsNothing);
      final files = storyFiles(items)
        ..remove('2.png')
        ..['3.wav'] = [1];
      storyPicker = () async => XFile.fromData(packStory(files));
      await hit('打开故事包');
      await wait(find.textContaining('缺少 2.png'));
      expect(find.textContaining('损坏 3.wav'), findsOneWidget);
      storyPicker = () async => XFile.fromData(bytes);
      await hit('打开故事包');
      await wait(find.text('蓝色的风车$other'));
      expect(
        (t.widget<Image>(find.byType(Image).last).image as MemoryImage).bytes,
        items[1].bytes,
      );
      for (int i = 0; i < 2; i++) {
        await tap(find.text('播放核对').at(i));
        for (int j = 0; j < 60; j++) {
          await t.pump(const Duration(milliseconds: 100));
          if (find.textContaining('毫秒').evaluate().length > i &&
              !t
                  .widget<Text>(find.textContaining('毫秒').at(i))
                  .data!
                  .startsWith('0 /')) {
            break;
          }
        }
        final progress = t.widget<Text>(find.textContaining('毫秒').at(i)).data!;
        debugPrint(progress);
        expect(int.parse(progress.split(' ').first), greaterThan(0));
      }
      await hit('关闭故事包');
      expect(find.textContaining('蓝色的风车'), findsNothing);
    }
  });
}

import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

import 'package:crypto/crypto.dart';

import 'dart:convert';

import 'package:yangyang/features/short_clips.dart';
import 'package:file_selector/file_selector.dart';
import 'package:yangyang/api/client.g.dart' hide Archive;
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:yangyang/features/identity/data/identity_repository.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('剪辑、逐人核对、预览及另存', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = Transport();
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
    Future<void> tap(Finder f, String label) async {
      FocusManager.instance.primaryFocus?.unfocus();
      for (var i = 0; i < 120 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(f, findsWidgets, reason: label);
      await t.pump(const Duration(milliseconds: 150));
      for (int k = 0; k < 5; k++) {
        await Scrollable.ensureVisible(t.element(f.last), alignment: 0.5);
        await t.pump(const Duration(milliseconds: 150));
        if (f.last.hitTestable().evaluate().isNotEmpty) break;
      }
      expect(f.last.hitTestable(), findsOneWidget, reason: label);
      await t.pump(const Duration(milliseconds: 300));
      await t.tap(f.last);
      await t.pump(const Duration(milliseconds: 350));
    }

    Future<void> hit(String label) => tap(find.text(label), label);

    Future<void> see(String text) async {
      for (
        var i = 0;
        i < 200 && find.textContaining(text).evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.textContaining(text), findsWidgets, reason: text);
    }

    const restore = bool.fromEnvironment('READ_BACK');
    const phone = String.fromEnvironment('PHONE');
    expect(Uri.parse(Transport.origin).host, '127.0.0.1');
    expect(const bool.fromEnvironment('ISOLATED_HEALTH_SIMULATOR'), isTrue);
    final data = await link.send('GET', '/fixture/${phone.substring(7)}');
    final pass = data['password'] as String;
    if (restore) {
      expect(await repo.restore(), isNotNull);
    } else {
      await repo.login(phone, pass);
      final board = await repo.authenticated((api, t) => api.deviceBoard(t));
      if (!board.here.trusted) {
        expect(board.canRecover, isTrue);
        final trusted = await repo.authenticated(
          (api, t) => api.approveDevice(
            DeviceApproval(
              password: pass,
              recover: true,
              code: board.here.code,
            ),
            t,
          ),
        );
        expect(trusted.trusted, isTrue);
      }
    }

    final home = (await repo.authenticated((a, t) => a.localFamilies(t)))
        .items
        .single;
    final rows = (data['rows'] as List).cast<Map<String, dynamic>>().toList();
    final owner = rows.first['author'] as String;
    final original = sha256
        .convert(base64Decode(rows.first['photo']))
        .toString();
    final n = phone.substring(7);
    final temp = await getTemporaryDirectory();
    final leftover = File(
      '${(await clipFolder()).path}/Clip-11111111-1111-1111-1111-111111111111.mp4',
    );
    await clipRecovery;
    expect(await leftover.exists(), isFalse);
    bool cancel = true;
    File? file;
    await t.pumpWidget(
      MaterialApp(
        home: ShortClips(
          owner: owner,
          home: home,
          repo: repo,
          rows: rows,
          pick: () async =>
              XFile.fromData(base64Decode(data['voice']), name: 'voice.wav'),
          destination: (method, args) async {
            switch (method) {
              case 'pickStories':
                return !cancel;
              case 'writeStory':
                final m = args as Map;
                file = File('${temp.path}/${m["name"]}');
                await file!.writeAsBytes(m['bytes'] as Uint8List, flush: true);
              case 'finishStories':
                if (args != true) await file?.delete();
              default:
                throw StateError(method);
            }
            return null;
          },
        ),
      ),
    );
    await t.pump();
    expect(find.text('另存副本'), findsNothing);
    await t.enterText(find.byType(TextField).first, '虚构接收人');
    await hit('核对短片权限');
    if (!restore) {
      await tap(find.textContaining('允许短片转交'), '允许一人');
      expect(find.text('追加片段'), findsNothing);
      await tap(find.textContaining('允许短片转交'), '允许另一人');
    }
    await hit('已核对本项画面和声音的使用许可');
    await hit('追加片段');
    await tap(find.byType(DropdownButton<int>), '换片');
    await tap(find.textContaining('2 · 视频'), '视频');
    await hit('核对短片权限');
    await hit('已核对本项画面和声音的使用许可');
    await hit('追加片段');
    await hit('撤销上一步');
    expect(find.textContaining('第2段'), findsNothing);
    await hit('追加片段');
    await t.enterText(find.byType(TextField).at(1), '2');
    await t.enterText(find.byType(TextField).at(2), '10');
    await hit('剪裁');
    await hit('撤销上一步');
    await see('素材2 · 0 至 末尾');
    await t.enterText(find.byType(TextField).at(1), '2');
    await t.enterText(find.byType(TextField).at(2), '10');
    await hit('剪裁');
    await hit('截帧定格一秒');
    await see('定格');
    await hit('撤销上一步');
    for (final action in ['两倍速', '淡化转场', '降低轻噪声']) {
      await hit(action);
      expect(find.text(action), findsNothing);
      await hit('撤销上一步');
      await hit(action);
    }
    await t.enterText(find.byType(TextField).last, '旧字幕');
    await hit('应用字幕');
    await hit('撤销上一步');
    expect(
      t.widget<TextField>(find.byType(TextField).last).controller!.text,
      isEmpty,
    );
    await t.enterText(find.byType(TextField).last, '春日同行');
    await hit('应用字幕');
    await hit('选择配音 WAV');
    await see('移除配音');
    await hit('撤销上一步');
    expect(find.text('移除配音'), findsNothing);
    await hit('选择配音 WAV');
    await hit('已核对配音许可，同意交给本地服务合成');
    for (final ext in ['mp4', 'gif']) {
      cancel = true;
      await hit(ext == 'mp4' ? '预览 MP4' : '预览无声 GIF');
      await see('左为首帧');
      if (ext == 'mp4') await hit('播放完整短片');
      await Scrollable.ensureVisible(
        t.element(find.textContaining('左为首帧')),
        alignment: 0.9,
      );
      for (int i = 0; i < 100; i++) {
        await t.pump(const Duration(milliseconds: 100));
        if (t
                .widget<CheckboxListTile>(find.byType(CheckboxListTile).last)
                .onChanged !=
            null) {
          break;
        }
      }
      expect(
        t
            .widget<CheckboxListTile>(find.byType(CheckboxListTile).last)
            .onChanged,
        isNotNull,
        reason: ext,
      );
      await tap(find.byType(Checkbox).last, '核对成品');
      await hit('另存副本');
      await see('已取消，保留预览');
      cancel = false;
      await hit('另存副本');
      await see('已另存副本');
      expect(file!.path, endsWith('Copy.$ext'));
      await link.send(
        'POST',
        '/output/$n/$ext',
        body: {'data': base64Encode(await file!.readAsBytes())},
      );
      await file!.delete();
    }
    expect(
      sha256.convert(base64Decode(rows.first['photo'])).toString(),
      original,
    );
    if (restore) {
      CardFrame request([String stamp = '', String key = '']) => CardFrame(
        family: home.familyId,
        member: home.member,
        record: rows.first['id'],
        mode: 'clip',
        digest: original,
        recipient: sha256.convert(utf8.encode('虚构接收人')).toString(),
        subject: key,
        revision: stamp,
      );
      final state = await repo.authenticated(
        (a, t) => a.cardFrame(request(), t),
      );
      await repo.authenticated(
        (a, t) =>
            a.cardFrame(request(state.revision, state.subjects.first.key), t),
      );
      await see('授权变化');
      expect(find.byType(Image), findsNothing);
      await repo.signOut();
      await repo.login(data['other']['phone'], data['other']['password']);
      await t.pump();
      expect(find.text('追加片段'), findsNothing);
      await repo.signOut();
    } else {
      await hit('撤销上一步');
      expect(find.textContaining('左为首帧'), findsNothing);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pump();
      expect(find.text('追加片段'), findsNothing);
      await leftover.writeAsBytes([1, 2, 3], flush: true);
    }
  });
}

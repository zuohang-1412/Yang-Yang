import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/service_exit.dart';
import 'package:yangyang/features/exit_package.dart';

import 'accounts.dart';
import 'backup_sample.dart';

import 'dart:io';

import 'package:yangyang/api/client.g.dart' hide Archive;
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Link extends Transport {
  bool offline = false, drop = true;
  int clouds = 0;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) throw const ApiFailure('network');

    if (body?['item'] == 'cloud-1') clouds++;
    final result = await super.send(method, path, body: body, token: token);
    if (drop && body?['item'] == 'profile') {
      drop = false;
      throw const ApiFailure('network');
    }
    return result;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('停服迁出', (t) async {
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
      debugPrint("tap $label");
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

    const mode = String.fromEnvironment('MODE', defaultValue: 'start');
    final platform = Platform.isIOS ? 'ios' : 'android';
    addTearDown(() {
      exitDelivery = null;
      exitPicker = null;
    });
    if (mode == 'read') {
      expect(await repo.diaryOwner(), isNull);
      await t.pumpWidget(
        UncontrolledProviderScope(container: c, child: const YangYangApp()),
      );
      await t.pumpAndSettle();
      final media = ExitPackage('personal', 'YY0000000001');
      media.add('clip', '视频', sampleVideo(), format: 'mp4');
      media.add(
        'photo',
        '照片',
        base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
        ),
        format: 'png',
      );
      final read = await inspectExit(media.encode());
      expect(read.readable, 2, reason: describeExit(read));
      final source = Platform.isIOS ? 'android' : 'ios';
      for (final section in ['personal', 'family']) {
        final result = await link.send(
          'POST',
          '/fixture/packages/$source-$section',
          body: {},
        );
        final bytes = base64Decode(result['data']);
        link.offline = true;
        final zip = ZipDecoder().decodeBytes(bytes);
        final text = zip.files
            .map((e) => utf8.decode(e.content, allowMalformed: true))
            .join();
        expect(text, contains(section == 'personal' ? '私密日记' : '授权故事'));
        expect(text, isNot(contains('不可迁出')));
        expect(text, isNot(contains('他人私人文件')));
        final damaged = Archive();
        for (final file in zip.files) {
          damaged.addFile(
            file.name.startsWith('records/1.')
                ? ArchiveFile.bytes(file.name, [1])
                : file,
          );
        }
        for (final bad in [true, false]) {
          exitPicker = () async =>
              bad ? ZipEncoder().encodeBytes(damaged) : bytes;
          await hit('离线核验迁出包');
          await see(
            bad
                ? '损坏\n'
                : section == 'personal'
                ? '缺件或损坏 1 份'
                : '缺件或损坏 0 份',
          );
          await see('exit@yangyang.example');
          await hit('关闭核验');
        }
        link.offline = false;
      }
      return;
    }
    if (mode == 'start') {
      final other = await testSession(
        ApiClient(link),
        Platform.isIOS ? '13900148965' : '13900148964',
        '禾乙',
      );
      final owner = (await testAccount(
        repo,
        Platform.isIOS ? '13900148963' : '13900148962',
        '禾甲',
      )).profile.yangyangId;
      await link.send(
        'POST',
        '/fixture/seed/$owner/${other.profile.yangyangId}',
        body: {},
      );
      await diaryRows(
        owner,
        append: {
          'author': owner,
          'body': '私密日记',
          'kind': '时光日记',
          'photoHash': 'missing',
          'time': '2026-12-24',
        },
      );
    } else {
      expect(await repo.diaryOwner(), isNotNull);
      link.drop = false;
    }
    link.offline = true;
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await t.pumpAndSettle();
    link.offline = false;
    await hit('重新连接');
    for (final name in ['提醒与免打扰', '免费额度']) {
      debugPrint('icon $name');
      final f = find.byTooltip(name);
      await Scrollable.ensureVisible(t.element(f.last));
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
      await t.tap(f.last);
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
    }

    await see('个人云空间 · 5 GB');
    await see('停服演练');
    if (mode == 'start') {
      await hit('迁出个人资料');
      await see('迁出未确认');
      expect(link.clouds, 1);
      expect(link.drop, isFalse);
      return;
    }
    final sent = <String>[];
    exitDelivery = (file, section) async {
      final bytes = await file.readAsBytes();
      final report = await inspectExit(bytes);
      expectSync(report.issues.length, section == 'personal' ? 1 : 0);
      await link.send(
        'POST',
        '/fixture/packages/$platform-$section',
        body: {'data': base64Encode(bytes)},
      );
      sent.add(section);
    };
    for (final personal in [true, false]) {
      await hit(personal ? '迁出个人资料' : '迁出家庭资料');
      await see(personal ? '隔离样本' : '获准导出');
      await hit('复核并保存');
      await see('未确认异机备份');
    }
    await hit('选批迁出个人资料');
    await hit('隔离样本 · cloud-1');
    await hit('生成本批');
    await see('独立可读 1 份');
    await hit('取消');
    expect(link.clouds, 0);
    expect(sent, ['personal', 'family']);
  });
}

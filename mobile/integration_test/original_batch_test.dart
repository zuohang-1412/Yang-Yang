import 'dart:async';

import 'package:yangyang/features/reminders.dart' show vault;

import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:yangyang/features/archive_formats.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart' hide Archive;
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/app/yangyang_app.dart';

import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'accounts.dart';
import 'backup_sample.dart';

class _Link extends Transport {
  bool offline = false;
  Completer<void>? hold;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) throw const ApiFailure('network');
    final response = await super.send(method, path, body: body, token: token);
    await hold?.future;
    return response;
  }
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  if (Platform.isIOS) {
    // Let iOS deliver initial accessibility state before testWidgets records
    // the baseline number of semantics handles. Keep leak checks enabled.
    setUpAll(() async {
      final previous = binding.framePolicy;
      binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
      runApp(const SizedBox.shrink());
      await binding.waitUntilFirstFrameRasterized;
      await binding.endOfFrame;
      binding.framePolicy = previous;
    });
  }
  testWidgets('本人原件正式入口、实况与电脑核对', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    const number = int.fromEnvironment('YY_FIXTURE');
    expect(number, inInclusiveRange(1000, 9999));
    final link = _Link();
    final api = ApiClient(link);
    final name = 'batch$number';
    final repo = IdentityRepository(
      api,
      FlutterSecureStorage(
        aOptions: AndroidOptions(storageNamespace: name),
        iOptions: IOSOptions(
          accountName: name,
          accessibility: KeychainAccessibility.unlocked_this_device,
        ),
      ),
    );
    final c = ProviderContainer(
      overrides: [identityProvider.overrideWithValue(repo)],
    );
    addTearDown(c.dispose);
    addTearDown(link.close);
    Future<void> wait(String label) async {
      for (int i = 0; i < 120 && !t.any(find.text(label)); i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.text(label), findsWidgets, reason: label);
    }

    Future<void> hit(String label) async {
      await wait(label);
      final f = find.text(label).last;
      await Scrollable.ensureVisible(t.element(f), alignment: 0.45);
      await t.pumpAndSettle();
      debugPrint('STEP $label');
      await t.tap(f);
      await t.pumpAndSettle();
    }

    const cold = bool.fromEnvironment('READ_BACK');
    if (!cold) await testAccount(repo, '139000${number}1', '虚构原件');
    final owner = (await repo.diaryOwner())!;
    final scope = '${IdentityRepository.sessionKey}.scope.$owner.个人';
    await vault.write(key: scope, value: '1');
    addTearDown(() => vault.delete(key: scope));
    if (!cold) {
      final movie = sampleVideo();
      final messenger = t.binding.defaultBinaryMessenger;
      int pos = 0;
      messenger.setMockMethodCallHandler(clipChannel, (call) async {
        if (call.method != 'readVideo') return null;
        final start = pos;
        pos = (pos + 131072).clamp(0, movie.length);
        return movie.sublist(start, pos);
      });
      try {
        for (final missing in [true, false]) {
          await diaryRows(
            owner,
            appendActive: () => true,
            append: {
              'author': owner,
              'kind': '时光日记',
              'time': '2022-06-09',
              'body': '不带走的私人正文',
              'subject': '自己',
              if (missing) ...{
                'video': sha256.convert(movie).toString(),
                'videoBytes': movie.length,
              } else
                '_clip': (Uri url) async {},
            },
          );
        }
      } finally {
        messenger.setMockMethodCallHandler(clipChannel, null);
      }
      for (final fields in <Map<String, dynamic>>[
        for (int i = 0; i < 11; i++)
          {
            'photo': i == 5
                ? 'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAVklEQVR4nO3PQQ0AQAgEMbQgDv8KjlOxH9JkBEzrTW+yno1W0XsAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACAE4APjVFxaDpD3P4AAAAASUVORK5CYII='
                : 'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAUklEQVR4nO3PMQ0AAAgDMLQgDv8OhgQuviY10Mr0q568KgEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQGBywK9kHFpfO54dgAAAABJRU5ErkJggg==',
          },
        {'photoHash': '缺件'},
        {
          'photo': 'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAUklEQVR4nO3PMQ0AAAgDMLQgDv8OhgQuviY10Mr0q568KgEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQGBywK9kHFpfO54dgAAAABJRU5ErkJggg==',
          'viewOnly': true,
        },
        {
          'photoHash': '不可见',
          'permissions': ['download'],
        },
        for (final family in ['a', 'b'])
          {
            'photo': 'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAUklEQVR4nO3PMQ0AAAgDMLQgDv8OhgQuviY10Mr0q568KgEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQGBywK9kHFpfO54dgAAAABJRU5ErkJggg==',
            'journalPeople': {'member:$family:other': '同名'},
          },
      ]) {
        await diaryRows(
          owner,
          appendActive: () => true,
          append: {
            'author': owner,
            'kind': '影像',
            'time': '2025-01-01',
            'body': '不带走的私人正文',
            'subject': '自己',
            ...fields,
          },
        );
      }
    }
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await t.pumpAndSettle();
    {
      await wait('今日待办');
      await t.tap(find.byTooltip('个人空间'));
      await t.pumpAndSettle();
    }
    await hit('人生档案库');

    await hit('导出预览');
    await hit('原始影像');
    await hit('原图整理与批量带走');
    await wait('符合 14 件 · 已勾选 0 件');
    expect(find.textContaining('重复候选'), findsWidgets);
    expect(find.textContaining('相似候选'), findsWidgets);
    final checks = find.byType(CheckboxListTile);
    Future<void> choose(int i) async {
      final f = checks.at(i);
      await Scrollable.ensureVisible(t.element(f), alignment: .5);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    Future<void> annotate(int i) async {
      final target = t.element(find.byType(ExpansionTile).at(i));
      final tile = find.byElementPredicate((e) => e == target);
      await Scrollable.ensureVisible(t.element(tile), alignment: .3);
      await t.pumpAndSettle();
      await t.tap(find.descendant(of: tile, matching: find.text('整理标签、实况与配文')));
      await t.pumpAndSettle();
      final fields = find.descendant(
        of: tile,
        matching: find.byType(TextFormField),
      );
      for (final (j, value) in [
        '小叶',
        '春游',
        '2023-12-31T23:59:00+08:00',
        '一',
        '散步',
      ].indexed) {
        await t.enterText(fields.at(j), value);
        await t.pump();
      }
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle();
    }

    final image = find.byType(Image).at(10);
    await Scrollable.ensureVisible(t.element(image), alignment: .5);
    await t.pumpAndSettle();
    expect(
      t
          .widget<RawImage>(
            find.descendant(of: image, matching: find.byType(RawImage)),
          )
          .image,
      isNotNull,
    );
    await hit('播放核对视频');
    await wait('关闭');
    for (
      int j = 0;
      j < 100 &&
          !t.any(find.text('重播')) &&
          !t.any(find.text('暂停')) &&
          !t.any(find.text('播放'));
      j++
    ) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.textContaining('无法播放'), findsNothing);
    expect(
      find.text('重播').evaluate().length +
          find.text('播放').evaluate().length +
          find.text('暂停').evaluate().length,
      greaterThan(0),
    );
    await hit('关闭');
    await wait('请核对视频与配对');
    await annotate(0);
    await annotate(11);
    await t.enterText(find.byType(TextFormField).first, '2023-12');
    await t.pumpAndSettle();
    await wait('符合 2 件 · 已勾选 0 件');
    await choose(0);
    await hit('带走所选原件与清单');
    await wait('请核对每组实况，一张照片和一段视频须一起选中');
    await choose(1);
    await wait("符合 2 件 · 已勾选 2 件");
    late List<int> delivered;
    bool sent = false;
    archiveDelivery = (file) async {
      final bytes = await file.readAsBytes();
      delivered = bytes;
      if (const bool.fromEnvironment('YY_INSPECT')) {
        final dir = await getApplicationSupportDirectory();
        await file.copy('${dir.path}/batch.zip');
        debugPrint('BATCHPATH ${dir.path}');
      }
      sent = true;
    };
    addTearDown(() {
      archiveDelivery = null;
    });
    await hit('带走所选原件与清单');
    await wait('已交给系统，请到电脑核对清单');
    expect(sent, isTrue);
    final zip = ZipDecoder().decodeBytes(delivered, verify: true);
    expect(
      zip.files.singleWhere((f) => f.name.endsWith('.mp4')).content,
      sampleVideo(),
    );
    final manifest = utf8.decode(zip.last.content);
    expect(manifest, isNot(contains('私人正文')));
    expect(manifest, contains('散步'));

    sent = false;
    await vault.delete(key: scope);
    await hit('带走所选原件与清单');
    await wait('已停止，请联网重新核对');
    expect(sent, isFalse);
    await vault.write(key: scope, value: '1');
    link.offline = true;
    await hit('重新核对本人原件');
    await wait('已停止，请联网重新核对');
    link.offline = false;
    await hit('重新核对本人原件');
    await wait('符合 14 件 · 已勾选 0 件');
    await choose(0);
    link.hold = Completer<void>();
    final button = find.text('带走所选原件与清单');
    await Scrollable.ensureVisible(t.element(button));
    await t.pumpAndSettle();
    await t.tap(button);
    await wait('取消整理');
    await t.tap(find.text('取消整理'));
    link.hold!.complete();
    await t.pumpAndSettle();
    await wait('已停止，请联网重新核对');
    expect(sent, isFalse);
    link.hold = null;
    await hit('重新核对本人原件');
    await wait('符合 14 件 · 已勾选 0 件');
    await choose(0);
    late Directory staged;
    archiveDelivery = (file) async {
      staged = file.parent;
      throw const FileSystemException('模拟目标写入失败');
    };
    await hit('带走所选原件与清单');
    await wait('已停止，请联网重新核对');
    expect(await staged.exists(), isFalse);
    await hit('重新核对本人原件');
    await wait('符合 14 件 · 已勾选 0 件');
    IdentityRepository.sessionRevision.value++;
    await t.pumpAndSettle();
    expect(find.byType(CheckboxListTile), findsNothing);
    debugPrint('BATCH OK cold=$cold');
  });
}

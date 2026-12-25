import 'dart:async';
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
import 'package:yangyang/features/archive_marks.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'accounts.dart';
import 'backup_sample.dart';

class _Link extends Transport {
  bool offline = false, inject = false;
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
    if (path == '/v1/archive/texts') await hold?.future;
    if (inject && path == '/v1/archive/texts') {
      for (final missing in [false, true]) {
        (response['texts'] as List).add(
          ArchiveText(
            copyId: 'gift-$missing',
            title: missing ? '虚构缺文' : '虚构已授权',
            byline: '虚构长辈',
            body: missing
                ? ''
                : List.generate(64, (i) => '虚构家书第$i行，雨后一起看彩虹。').join('\n'),
            accepted: '2026-01-01',
            missing: missing,
          ).toJson(),
        );
      }
    }
    if (inject && path == '/v1/timeline') {
      for (final home in ['一', '二']) {
        (response['items'] as List).add(
          TimelineItem(
            family: home,
            member: '虚构成员$home',
            label: '小禾 · 同名家',
            kind: '成长',
            title: '虚构共读$home',
            date: '2025-01-01',
            download: false,
          ).toJson(),
        );
      }
    }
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
  testWidgets('人生档案真实入口、跨年与离线重启', (t) async {
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = _Link();
    final api = ApiClient(link);
    final repo = IdentityRepository(api, vault);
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

    const marker = 'timeline.cold.130';
    final cold = await vault.read(key: marker) != null;
    final base = DateTime.now().millisecondsSinceEpoch % 1000000;
    String phone(int i) =>
        '139${base.toString().padLeft(6, "0")}${Platform.isIOS ? 1 : 2}$i';
    if (!cold) await testAccount(repo, phone(1), '虚构雨滴');
    final owner = (await repo.diaryOwner())!;
    if (!cold) {
      for (final (day, title) in [
        ('2024-12-31', '虚构雪夜'),
        ('2025-01-01', '虚构新年'),
        ('2023-10-01', '虚构旧信'),
      ]) {
        final rows = await diaryRows(
          owner,
          appendActive: () => true,
          append: {
            'author': owner,
            'kind': '日记',
            'body': title,
            'subject': '自己',
            'date': false,
            'time': day,
          },
        );
        if (title == '虚构旧信') {
          await ArchiveMarks(owner).setLocal(rows.first['id'], true);
        }
      }
    }
    link.offline = cold;
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await t.pumpAndSettle();
    if (!cold) {
      await wait('今日待办');
      await t.tap(find.byTooltip('个人空间'));
      await t.pumpAndSettle();
    }
    await hit('人生档案库');
    await wait('虚构新年');
    if (!cold) expect(find.text('虚构旧信'), findsNothing);
    Future<void> refresh() async {
      await t.tap(find.byTooltip('重新核对'));
      await t.pumpAndSettle();
    }

    if (cold) {
      expect(find.textContaining('尚未联网核对'), findsOneWidget);
      await hit('导出预览');
      await wait('未能联网核对，请重连后刷新');
      link.offline = false;
      await t.tap(find.byTooltip('刷新资格'));
      await wait('已选实有 3 件 · 缺件 0 件');
      await hit('结构化数据');
      await wait('已选实有 5 件 · 缺件 2 件');
      expect(find.text('2025-01-01 · 虚构新年'), findsOneWidget);
      expect(find.text('已选实有 5 件 · 缺件 2 件'), findsOneWidget);
      await repo.signOut();
      await t.pumpAndSettle();
      await testAccount(repo, phone(2), '虚构雨滴');
      await t.pumpAndSettle();
      expect(find.textContaining('虚构新年', skipOffstage: false), findsNothing);
      expect(find.textContaining('已选实有', skipOffstage: false), findsNothing);
      expect(await timelineRows((await repo.diaryOwner())!), isEmpty);
      await vault.delete(key: marker);
      debugPrint('COLD130 OK');
      return;
    }
    Future<void> checkPreview(int count) async {
      await hit('导出预览');
      await wait('已选实有 $count 件 · 缺件 0 件');
      expect(find.textContaining('虚构旧信'), findsNothing);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      await wait('全部年份');
    }

    await checkPreview(2);
    await hit('全部年份');
    await hit('2024 年');
    await wait('虚构雪夜');
    expect(find.text('虚构新年'), findsNothing);
    await hit('2024 年');
    await hit('全部年份');
    link.inject = true;
    await refresh();
    await wait('虚构共读一');
    await hit('全部人物');
    await hit('小禾 · 同名家 · 虚构成员二');
    await wait('虚构共读二');
    expect(find.text('虚构共读一'), findsNothing);
    await t.tap(find.byKey(const ValueKey('archive-person')));
    await t.pumpAndSettle();
    await hit('全部人物');
    link.inject = false;
    link.offline = true;
    await refresh();
    await wait('尚未联网核对，仅显示本机记录和已保存的归档设置');
    expect(find.text('虚构共读二'), findsNothing);
    link.offline = false;
    await refresh();
    await wait('虚构新年');
    expect(find.text('虚构共读一'), findsNothing);
    await hit('往事归档');
    await wait('虚构旧信');
    await hit('记录详情与编辑');
    await hit('移出往事归档');
    await hit('仅本机');
    await wait('已移出往事归档');
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    await hit('全部年份');
    await hit('2023 年');
    await wait('虚构旧信');
    await hit('回收站');
    await wait('本机回收站为空');
    final old = (await diaryRows(owner))
        .singleWhere((r) => r['body'] == '虚构旧信');
    final details = find.descendant(
      of: find.byKey(ValueKey(('record', old['id']))),
      matching: find.text('记录详情与编辑'),
    );
    await t.ensureVisible(details);
    await t.pumpAndSettle();
    await t.tap(details);
    await t.pumpAndSettle();
    final remove = find.byKey(ValueKey("remove-${old['id']}"));
    await t.ensureVisible(remove);
    await t.pumpAndSettle();
    await t.tap(remove);
    await t.pumpAndSettle();
    await hit('确认删除');
    Future<void> checkTrash(bool deleted) async {
      for (int i = 0; i < 100; i++) {
        await t.pump(const Duration(milliseconds: 100));
        final saved = (await diaryRows(
          owner,
          includeTrash: true,
        )).singleWhere((r) => r['id'] == old['id']);
        if ((saved['trashedAt'] != null) == deleted) return;
      }
      fail('回收站状态不符');
    }

    await checkTrash(true);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    await wait('全部年份');
    expect(find.text('虚构旧信'), findsNothing);
    await checkPreview(2);
    await hit('回收站');
    await hit('恢复');
    await checkTrash(false);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    await wait('虚构旧信');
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
            'body': '',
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
      {
        'photo': 'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAUklEQVR4nO3PMQ0AAAgDMLQgDv8OhgQuviY10Mr0q568KgEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQGBywK9kHFpfO54dgAAAABJRU5ErkJggg==',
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
          'body': '',
          'subject': '自己',
          ...fields,
        },
      );
    }
    link.inject = true;
    await hit('导出预览');
    await wait('已选实有 3 件 · 缺件 0 件');
    Future<void> check(String type) async {
      late Archive zip;
      archiveDelivery = (file) async {
        zip = ZipDecoder().decodeBytes(await file.readAsBytes(), verify: true);
        if (const bool.fromEnvironment('YY_INSPECT')) {
          final dir = await getApplicationSupportDirectory();
          await file.copy('${dir.path}/inspect-$type.zip');
          debugPrint('INSPECT ${dir.path}');
        }
      };
      await hit('生成并试读导出包');
      await wait('已试读核对，保存结果请在目标位置确认');
      dynamic read(String name) =>
          jsonDecode(utf8.decode(zip.findFile(name)!.content));
      final m = read('manifest.json');
      expect(m['format'], type);
      for (final f in zip.files.where((f) => f.name != 'manifest.json')) {
        expect(sha256.convert(f.content).toString(), m['sha256'][f.name]);
      }
      final records = read('records.json') as List;
      expect(
        records.every((e) => e['author'] == owner || e['author'] == '虚构长辈'),
        isTrue,
      );
      expect(records.any((e) => e['originalDate'] == '2025-01-01'), isTrue);
      if (type != 'diary') {
        expect(
          records.any((e) => e['missing'] == true && e['file'] == null),
          isTrue,
        );
        expect(
          zip.files.any(
            (f) => f.name.endsWith('.png') && f.content.first == 137,
          ),
          isTrue,
        );
      }
      if (type == 'originals' || type == 'data') {
        final videos = records.where((r) => r['kind'] == 'video').toList();
        expect(videos.length, 2);
        expect(
          videos.where((r) => r['missing'] == true && r['file'] == null),
          hasLength(1),
        );
        final video = videos.singleWhere((r) => r['missing'] == false);
        expect(video['originalDate'], '2022-06-09');
        expect(zip.findFile(video['file'])!.content, movie);
      }
      if (type == 'pdf' || type == 'data') {
        expect(
          records.any(
            (e) => e['body'].startsWith('虚构家书') && e['originalDate'] == null,
          ),
          isTrue,
        );
      }
      if (type == 'pdf') {
        expect(records.any((e) => e['cover'] == true), isTrue);
        expect(
          ascii.decode(zip.findFile('memoir.pdf')!.content.take(5).toList()),
          '%PDF-',
        );
      }
      if (type == 'diary') {
        expect(
          zip.files.any(
            (f) =>
                f.name.endsWith('.txt') &&
                utf8.decode(f.content).contains('虚构新年'),
          ),
          isTrue,
        );
      }

      debugPrint('READ130 $type');
    }

    addTearDown(() {
      archiveDelivery = null;
    });
    link.hold = Completer<void>();
    var cancelledDelivery = false;
    archiveDelivery = (_) async {
      cancelledDelivery = true;
    };
    await t.tap(find.text('生成并试读导出包'));
    await wait('取消导出');
    await t.tap(find.text('取消导出'));
    await t.pump();
    link.hold!.complete();
    link.hold = null;
    await t.tap(find.byTooltip('刷新资格'));
    await wait('已选实有 3 件 · 缺件 0 件');
    expect(cancelledDelivery, isFalse);
    await check('diary');
    await hit('原始影像');
    await wait('已选实有 2 件 · 缺件 2 件');
    await check('originals');
    await hit('PDF 回忆录');
    await wait('已选实有 5 件 · 缺件 2 件');
    expect(find.text('用作封面'), findsOneWidget);
    await hit('用作封面');
    await wait('已选照片封面');
    await check('pdf');
    await t.tap(find.byType(CheckboxListTile).first);
    await t.pumpAndSettle();
    await wait('纯文字封面');
    await wait('已选实有 4 件 · 缺件 2 件');
    await t.tap(find.byType(CheckboxListTile).first);
    await t.pumpAndSettle();
    await hit('结构化数据');
    await wait('虚构已授权 · 虚构长辈');
    await check('data');
    link.inject = false;
    var leaked = false;
    archiveDelivery = (_) async {
      leaked = true;
    };
    await hit('生成并试读导出包');
    await wait('未导出，请联网刷新并重新选择');
    expect(leaked, isFalse);
    await t.tap(find.byTooltip('刷新资格'));
    await wait('已选实有 5 件 · 缺件 2 件');
    expect(find.textContaining('虚构已授权'), findsNothing);
    expect(find.textContaining('虚构缺文'), findsNothing);
    if (Platform.isAndroid && const bool.fromEnvironment('YY_CANCEL')) {
      archiveDelivery = null;
      await hit('生成并试读导出包');
      final cache = await getTemporaryDirectory();
      debugPrint('CANCEL130');
      for (int i = 0; i < 300; i++) {
        await t.pump(const Duration(milliseconds: 100));
        if (!cache
            .listSync(recursive: true)
            .any(
              (e) =>
                  e.path.contains('archive-') || e.path.contains('yy-export-'),
            )) {
          break;
        }
      }
      expect(
        cache
            .listSync(recursive: true)
            .where(
              (e) =>
                  e.path.contains('archive-') || e.path.contains('yy-export-'),
            ),
        isEmpty,
      );
    }
    await vault.write(key: marker, value: 'yes');
    debugPrint('WARM130 OK');
  });
}

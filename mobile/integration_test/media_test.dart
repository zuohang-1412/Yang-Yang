import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/archive_marks.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'accounts.dart';
import 'backup_sample.dart';

class _Link extends Transport {
  bool offline = false, untrusted = false;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) throw const ApiFailure('network');
    final data = await super.send(method, path, body: body, token: token);
    if (untrusted && path == '/v1/personal-archive') data['trusted'] = false;
    return data;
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
  testWidgets('私人影像对照、取消、撤权和冷启', (t) async {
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
      final f = find.text(label).first;
      await Scrollable.ensureVisible(t.element(f), alignment: 0.45);
      await t.pumpAndSettle();
      debugPrint('STEP $label');
      await t.tap(f);
      await t.pumpAndSettle();
    }

    const marker = 'media.cold.131';
    final cold = await vault.read(key: marker) != null;
    final base = DateTime.now().millisecondsSinceEpoch % 1000000;
    String phone(int i) =>
        '139${base.toString().padLeft(6, "0")}${Platform.isIOS ? 1 : 2}$i';
    if (!cold) await testAccount(repo, phone(1), '虚构雨滴');
    final owner = (await repo.diaryOwner())!;

    final movie = sampleVideo();
    if (!cold) {
      final messenger = t.binding.defaultBinaryMessenger;
      var pos = 0;
      messenger.setMockMethodCallHandler(clipChannel, (call) async {
        if (call.method != 'readVideo') return null;
        final start = pos;
        pos = (pos + 131072).clamp(0, movie.length);
        return movie.sublist(start, pos);
      });
      const photo =
          'iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAFElEQVR4nGOwIREwjGoY1TB8NQAAsy20AUtA9AgAAAAASUVORK5CYII=';
      try {
        for (final fields in <Map<String, dynamic>>[
          {'photo': photo},
          {'photo': photo, 'backup': true},
          {'photo': photo},
          {'photo': photo, 'viewOnly': true},
          {'photo': photo, 'revoked': true},
          {'photo': photo, 'photoHash': 'bad'},
          {'photoHash': 'missing'},
          {'video': 'missing', 'videoBytes': movie.length},
          {
            'photo': 'iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAFElEQVR4nGNwJBEwjGoY1TB8NQAArIbDAWv6nXsAAAAASUVORK5CYII=',
          },
          {
            'photo': 'iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAFElEQVR4nGNwIxEwjGoY1TB8NQAApd/SAdu/HKsAAAAASUVORK5CYII=',
          },
          for (var i = 0; i < 2; i++) {'_clip': (Uri url) async {}},
        ]) {
          pos = 0;
          await diaryRows(
            owner,
            appendActive: () => true,
            append: {
              'author': owner,
              'kind': '时光日记',
              'time': '2026-01-01',
              'body': '虚构片段',
              'subject': '自己',
              ...fields,
            },
          );
        }
      } finally {
        messenger.setMockMethodCallHandler(clipChannel, null);
      }
    }
    final before = await diaryRows(owner);
    expect(before.length, 12);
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

    await hit('重复与相似影像');
    Future<void> refresh() async {
      await t.tap(find.byTooltip('重新扫描'));
      await t.pumpAndSettle();
    }

    if (cold) {
      await wait('无法核对权限，请联网后重试');
      link.offline = false;
      await refresh();
    }
    await wait('共 3 组 · 缺失或损坏 3 件');
    await wait('完全重复视频 · 2 处引用');
    Finder boxes(String title) => find.descendant(
      of: find.ancestor(of: find.text(title), matching: find.byType(Card)),
      matching: find.byType(CheckboxListTile),
    );
    final box = boxes('完全重复视频 · 2 处引用').first;
    expect(t.widget<CheckboxListTile>(box).value, false);
    await t.tap(box);
    await t.pumpAndSettle();
    final other = boxes('完全重复照片 · 3 处引用').first;
    await Scrollable.ensureVisible(t.element(other), alignment: 0.8);
    await t.pumpAndSettle();
    await t.tap(other);
    await t.pumpAndSettle();
    expect(t.widget<CheckboxListTile>(other).value, true);
    await hit('确认核对');
    await wait('已核对 1 项，保留全部');
    await hit('取消勾选');
    expect(t.widget<CheckboxListTile>(box).value, false);
    expect(t.widget<CheckboxListTile>(other).value, true);
    await wait('完全重复照片 · 3 处引用');
    await t.scrollUntilVisible(
      find.text('相似照片 · 仅供对照'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    expect(find.byType(Image), findsWidgets);
    link.untrusted = true;
    await refresh();
    await wait('无法核对权限，请联网后重试');
    expect(find.byType(Image), findsNothing);
    expect(find.byType(CheckboxListTile), findsNothing);
    expect(find.textContaining('处引用'), findsNothing);
    link.untrusted = false;
    await refresh();
    await wait('共 3 组 · 缺失或损坏 3 件');
    expect(
      t
          .widgetList<CheckboxListTile>(find.byType(CheckboxListTile))
          .every((b) => b.value == false),
      isTrue,
    );
    expect(await diaryRows(owner), before);
    for (final row in before.where(
      (e) => e['video'] != null && e['video'] != 'missing',
    )) {
      final bytes = <int>[];
      await backupClip(owner, row, (part) async {
        bytes.addAll(part);
      });
      expect(base64Decode(ascii.decode(bytes)), movie);
    }
    final marks = ArchiveMarks(owner);
    final id = before.firstWhere((e) => e['backup'] == true)['id'];
    await marks.setLocal(id, true);
    await refresh();
    await wait('完全重复照片 · 2 处引用');
    await marks.setLocal(id, false);
    link.offline = true;
    await refresh();
    await wait('无法核对权限，请联网后重试');
    expect(find.byType(CheckboxListTile), findsNothing);
    link.offline = false;
    await refresh();
    await wait('共 3 组 · 缺失或损坏 3 件');
    if (cold) {
      await repo.signOut();
      await t.pumpAndSettle();
      await testAccount(repo, phone(2), '虚构雨滴');
      expect(find.byType(CheckboxListTile, skipOffstage: false), findsNothing);
      expect(await diaryRows((await repo.diaryOwner())!), isEmpty);
      await vault.delete(key: marker);
      debugPrint('COLD131 OK');
    } else {
      await vault.write(key: marker, value: 'yes');
      debugPrint('WARM131 OK');
    }
  });
}

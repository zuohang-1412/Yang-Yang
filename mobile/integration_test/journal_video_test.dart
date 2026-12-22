import 'dart:io';

import 'package:yangyang/features/diary_store.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/rendering.dart';

import 'dart:ui' as ui;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'package:video_player/video_player.dart';

import 'accounts.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('从私人日记选择虚构短视频并播放', (t) async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    c.listen(identityProvider, (_, _) {});
    final repo = c.read(identityProvider);
    await testAccount(
      repo,
      Platform.isIOS ? '13900011331' : '13900011332',
      '虚构短片',
    );
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await t.pumpAndSettle();
    Future<void> hit(Finder f) async {
      for (var i = 0; i < 60 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      await Scrollable.ensureVisible(t.element(f.last), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(f.last);
      await t.pumpAndSettle();
    }

    await hit(find.text('私人日记'));
    await hit(find.byType(DropdownButton<String>));
    await hit(find.text('时光日记'));
    // First dismiss the system picker, then choose the 50 MiB moving bar fixture.
    final before = await diaryRows((await repo.diaryOwner())!);
    final button = find.text('选短视频并保存到本机');
    await hit(button);
    final cancelled = find.text('已取消选择视频');
    for (var i = 0; i < 900 && cancelled.evaluate().isEmpty; i++) {
      await t.pump(const Duration(milliseconds: 200));
    }
    expect(cancelled, findsOneWidget);
    expect(await diaryRows((await repo.diaryOwner())!), before);
    await hit(button);
    for (var i = 0; i < 900 && find.text('播放本机视频').evaluate().isEmpty; i++) {
      await t.pump(const Duration(milliseconds: 200));
    }
    final owner = (await repo.diaryOwner())!;
    final row = (await diaryRows(owner)).first;
    expect(row['videoBytes'], clipLimit);
    final watch = Stopwatch()..start();
    await readClip(owner, row['id'], () => true, (url) async {
      final client = HttpClient();
      try {
        final response = await (await client.getUrl(url)).close();
        expect((await sha256.bind(response).single).toString(), row['video']);
      } finally {
        client.close(force: true);
      }
    });
    debugPrint('50 MiB verified in ${watch.elapsedMilliseconds} ms');
    await hit(find.text('播放本机视频'));
    await t.tap(find.text('播放'));
    final frames = <int>[];
    for (var i = 0; i < 2; i++) {
      await t.pump(const Duration(milliseconds: 1100));
      final boundary = t
          .element(find.byType(VideoPlayer))
          .findAncestorRenderObjectOfType<RenderRepaintBoundary>()!;
      final image = await boundary.toImage();
      final data = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      var x = 0, count = 0;
      for (var j = 0; j < data.lengthInBytes; j += 4) {
        if (data.getUint8(j) > 200 &&
            data.getUint8(j + 1) > 140 &&
            data.getUint8(j + 2) < 80) {
          x += j ~/ 4 % image.width;
          count++;
        }
      }
      image.dispose();
      debugPrint('yellow pixels $count at ${x ~/ (count + 1)}');
      frames.add(x ~/ (count + 1));
    }
    expect(frames.last, greaterThan(frames.first));
    final player = t.widget<VideoPlayer>(find.byType(VideoPlayer));
    expect(player.controller.value.position.inMilliseconds, greaterThan(300));
    await t.tap(find.text('暂停'));
    await t.pump(const Duration(milliseconds: 400));
    final c1 = player.controller;
    final paused = c1.value.position;
    await t.pump(const Duration(milliseconds: 500));
    expect(c1.value.position, paused);
    final slider = find.byType(Slider);
    final bounds = t.getRect(slider);
    await t.dragFrom(
      bounds.centerLeft + const Offset(26, 0),
      Offset(bounds.width / 2 - 26, 0),
    );
    await t.pump(const Duration(milliseconds: 800));
    expect(c1.value.isPlaying, isFalse);
    expect(
      c1.value.position.inMilliseconds,
      closeTo(c1.value.duration.inMilliseconds / 2, 500),
    );
    final target = c1.value.position;
    await t.tap(find.text('播放'));
    await t.pump(const Duration(seconds: 1));
    expect(c1.value.position, greaterThan(target));
    expect(c1.value.isPlaying, isTrue);
    expect(
      c1.value.duration - c1.value.position,
      greaterThan(const Duration(seconds: 1)),
    );
    await t.tap(find.text('关闭'));
    await t.pumpAndSettle();
    for (final background in [false, true]) {
      await hit(find.text('播放本机视频'));
      await t.tap(find.text('播放'));
      await t.pump(const Duration(milliseconds: 600));
      final current = t
          .widget<VideoPlayer>(find.byType(VideoPlayer))
          .controller;
      expect(current.value.isPlaying, isTrue);
      await t.dragFrom(
        bounds.centerLeft + const Offset(26, 0),
        Offset(bounds.width / 2 - 26, 0),
      );
      if (background) {
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      } else {
        await t.binding.handlePopRoute();
      }
      await t.pumpAndSettle();
      expect(find.byType(VideoPlayer), findsNothing);
    }
    expect(find.byType(VideoPlayer), findsNothing);
  });
}

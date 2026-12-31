import 'dart:io';
import 'dart:typed_data';

import 'package:yangyang/features/playlist.dart';
import 'package:yangyang/features/soothing.dart' show wave;
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:yangyang/features/account_storage.dart';

import 'package:yangyang/main.dart' as app;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('家庭播单与冷启', (t) async {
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

    const phase = int.fromEnvironment('PHASE');
    expect(Uri.parse(Transport.origin).host, '127.0.0.1');
    app.main();
    await settle();
    if (find.text('手机号登录').evaluate().isNotEmpty) await login(fixture);
    await tap(find.text('家庭播单'));
    PlaylistState getState() => t.state<PlaylistState>(find.byType(Playlist));
    final s = getState();
    Future<void> waitFor(bool Function() ok) async {
      for (int i = 0; i < 180 && !ok(); i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(ok(), true, reason: s.status);
    }

    Future<void> click(String label, {bool last = false}) async {
      final f = last ? find.text(label).last : find.text(label).first;
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f.hitTestable());
      await t.pump(const Duration(milliseconds: 100));
    }

    Future<void> playing(String version) => waitFor(
      () =>
          s.current?.version == version &&
          (s.player?.value.position.inMilliseconds ?? 0) > 300,
    );
    await waitFor(() => s.allowed);
    if (phase == 2) {
      expect(find.text('云朵'), findsOneWidget);
      expect(s.tracks.last.second, greaterThan(0));
      await click('播放');
      await playing('甲');
      await waitFor(() => s.status == '播放完毕');
      await tap(find.text('删除').first);
      await tap(find.text('确认删除'));
      await waitFor(() => !s.busy);
      expect(s.tracks.single.audio, isNull);
      return;
    }
    if (phase == 3) {
      expect(s.tracks.single.note, '云朵');
      await t.binding.handlePopRoute();
      await settle();
      await logout();
      await login(fixture + 1);
      await tap(find.text('家庭播单'));
      await waitFor(() => getState().allowed);
      expect(getState().tracks, isEmpty);
      return;
    }
    Uint8List signal(int seconds) {
      final data = Int16List(22050 * seconds);
      for (int i = 0; i < data.length; i++) {
        data[i] = (i % 97) - 48;
      }
      return data.buffer.asUint8List();
    }

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    bool fail = false, delay = false;
    final audio = wave(signal(14)).buffer.asUint8List();
    int requests = 0;
    server.listen((r) async {
      requests++;
      try {
        if (delay) await Future<void>.delayed(const Duration(seconds: 3));
        final out = r.response;
        if (fail) {
          out.statusCode = 404;
        } else {
          out.headers.set('Accept-Ranges', 'bytes');
          out.headers.set('Cache-Control', 'no-store');
          out.headers.contentType = ContentType('audio', 'wav');
          final range = r.headers.value('range');
          int start = 0, end = audio.length - 1;
          if (range != null) {
            final parts = range.substring(6).split('-');
            start = int.parse(parts.first);
            end = (int.tryParse(parts.last) ?? end).clamp(start, end);
            out.statusCode = 206;
            out.headers.set(
              'Content-Range',
              'bytes $start-$end/${audio.length}',
            );
          }
          out.contentLength = end - start + 1;
          out.add(audio.sublist(start, end + 1));
        }
        await out.close();
      } catch (_) {}
    });
    Future<void> enter(int index, String value) async {
      final f = find.byType(TextField).at(index);
      await t.ensureVisible(f);
      await t.enterText(f, value);
      await t.pump();
    }

    if (s.tracks.isEmpty) {
      await enter(0, '山');
      await enter(1, '甲');
      await enter(2, '2');
      s.receive(signal(6));
      await settle();
      await tap(find.text('添加自录'));
    }
    if (s.tracks.length == 1) {
      await enter(0, '山');
      await enter(1, '乙');
      await enter(2, '4');
      await enter(3, 'http://127.0.0.1:${server.port}/a.wav');
      await tap(find.text('我有权播放此外部节目'));
      await tap(find.text('添加外部节目'));
    } else {
      await tap(find.text('替换同版链接'));
      await t.enterText(
        find.byType(TextField).last,
        'http://127.0.0.1:${server.port}/a.wav',
      );
      await tap(find.text('确认替换同版链接'));
    }
    expect(s.tracks.length, 2);
    await tap(find.text('2.0 倍'));
    await tap(find.text('5 秒'));
    final order = find.text('顺序播放');
    await t.ensureVisible(order);
    await t.pumpAndSettle();
    final watch = Stopwatch()..start();
    await t.tap(order.hitTestable());
    await playing('甲');
    final offset = s.player!.value.position.inMilliseconds;
    final sample = Stopwatch()..start();
    await waitFor(
      () => s.player!.value.position.inMilliseconds - offset >= 1800,
    );
    final rate =
        (s.player!.value.position.inMilliseconds - offset) /
        sample.elapsedMilliseconds;
    debugPrint('甲进度与实时时长之比 $rate');
    expect(rate, inInclusiveRange(1.55, 2.5));
    await playing('乙');
    debugPrint('乙已播放 ${watch.elapsedMilliseconds} ms');
    expect(watch.elapsedMilliseconds, inInclusiveRange(2800, 4700));
    await waitFor(() => s.status == '定时已停止');
    debugPrint('跨曲停止 ${watch.elapsedMilliseconds} ms');
    expect(watch.elapsedMilliseconds, inInclusiveRange(4900, 5500));
    await tap(find.text('不限时'));
    await click('播放', last: true);
    await playing('乙');
    await waitFor(() => s.player!.value.position.inSeconds >= 2);
    await tap(find.text('记下此刻'));
    await t.enterText(find.byType(TextField).last, '云朵');
    await tap(find.text('确认保存'));
    final mark = s.tracks.last.second;
    expect(mark, greaterThan(0));
    expect(s.tracks.first.note, isEmpty);
    fail = true;
    await click('从书签播放');
    await waitFor(() => s.status.contains('请检查联网'));
    expect(s.tracks.last.second, mark);
    fail = false;
    await click('从书签播放');
    await playing('乙');
    await waitFor(() => s.player!.value.position.inSeconds > mark);
    await click('停止播放');
    delay = true;
    for (final revoke in [false, true]) {
      final before = requests;
      await click('播放', last: true);
      await waitFor(() => requests > before);
      if (revoke) {
        IdentityRepository.sessionRevision.value++;
      } else {
        await click('停止播放');
      }
      await t.pump(const Duration(seconds: 4));
      expect(s.player, isNull);
      expect(s.current, isNull);
    }
    expect(find.text('云朵'), findsNothing);
  });
}

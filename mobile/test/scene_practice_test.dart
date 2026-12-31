import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/scene_practice.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/scene_store.dart';

void main() {
  test('异常冷启只清临时录音，按账号、孩子隔离，删声音仍保留进度', () async {
    final root = await Directory.systemTemp.createTemp();
    addTearDown(() => root.delete(recursive: true));
    final a = SceneStore(root, 'a', '1'),
        b = SceneStore(root, 'b', '1'),
        c = SceneStore(root, 'a', '2');
    for (final s in [a, b, c]) {
      final draft = await s.draft();
      await draft.writeAsBytes([1, 2, 3]);
      await s.save('中文 · 古诗词', draft);
    }
    final abandoned = await a.draft();
    await abandoned.writeAsBytes([4]);
    await SceneStore.recover(root);
    expect(await abandoned.exists(), false);
    final item = (await a.history()).single;
    await a.removeAudio(item.id);
    expect((await a.history()).single.label, '中文 · 古诗词');
    expect(await a.audio(item.id).exists(), false);
    for (final s in [b, c]) {
      expect(await s.audio((await s.history()).single.id).exists(), true);
    }
  });

  test('临时写失败不发布，禁止跨授权提交，可重试并只记手记', () async {
    final root = await Directory.systemTemp.createTemp();
    addTearDown(() => root.delete(recursive: true));
    final a = SceneStore(root, 'a', '1'), b = SceneStore(root, 'b', '1');
    final f = await a.draft();
    await f.writeAsBytes([1]);
    await expectLater(b.save('x', f), throwsStateError);
    final block = await Directory('${f.parent.path}/progress').create();
    await expectLater(a.save('x', f), throwsA(isA<FileSystemException>()));
    expect(await a.history(), isEmpty);
    await block.delete();
    await a.save('x', f);
    await a.save('手记', null);
    expect((await a.history()).where((e) => e.recorded), hasLength(1));
    expect(await b.history(), isEmpty);
  });

  testWidgets('失焦不等下一帧即停录清稿', (t) async {
    final root = Directory.systemTemp.createTempSync();
    addTearDown(() => root.deleteSync(recursive: true));
    final m = t.binding.defaultBinaryMessenger;
    m.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (call) async => root.path,
    );
    String? path;
    bool cancelled = false;
    m.setMockMethodCallHandler(
      const MethodChannel('com.llfbandit.record/messages'),
      (call) async {
        switch (call.method) {
          case 'create':
            m.setMockMethodCallHandler(
              MethodChannel(
                'com.llfbandit.record/events/${call.arguments['recorderId']}',
              ),
              (call) async => null,
            );
          case 'hasPermission':
            return true;
          case 'start':
            path = call.arguments['path'];
            File(path!).writeAsBytesSync([1]);
          case 'cancel':
            cancelled = true;
        }
        return null;
      },
    );
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ScenePractice('a', 'b', () async => true),
          ),
        ),
      ),
    );
    Future<void> flush() async {
      for (int i = 0; i < 12; i++) {
        await t.pump();
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
    }

    await flush();
    final start = find.text('开始录音');
    await t.ensureVisible(start);
    await t.tap(start);
    await flush();
    expect(File(path!).existsSync(), true);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    for (int i = 0; i < 12; i++) {
      await t.idle();
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    expect(cancelled, true);
    expect(File(path!).existsSync(), false);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  });
}

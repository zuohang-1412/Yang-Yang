import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/main.dart' as client;

void main() {
  testWidgets('首屏无需网络、登录或等待跳转', (tester) async {
    var clients = 0;
    await HttpOverrides.runZoned(
      () async {
        client.main();
        await tester.pump();
        await tester.pumpAndSettle(const Duration(milliseconds: 16));
        expect(find.text('秧秧'), findsOneWidget);
        expect(find.text('陪你成长，陪你成家，陪你慢慢变老。'), findsOneWidget);
        await tester.pump(const Duration(seconds: 5));
        expect(find.text('秧秧'), findsOneWidget);
        expect(find.byType(EditableText), findsNothing);
      },
      createHttpClient: (_) {
        clients++;
        throw StateError('离线启动不应创建网络客户端');
      },
    );
    expect(clients, 0);
  });

  testWidgets('小屏在两倍字号下旋转，名称和品牌文案仍在屏幕内', (tester) async {
    final view = tester.view;
    addTearDown(view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    view.physicalSize = const Size(320, 568);
    client.main();
    for (final size in [const Size(320, 568), const Size(568, 320)]) {
      view.physicalSize = size;
      await tester.pumpAndSettle();
      for (final text in ['秧秧', '陪你成长，陪你成家，陪你慢慢变老。']) {
        final label = find.text(text);
        expect(label, findsOneWidget);
        final rect = tester.getRect(label);
        expect((Offset.zero & size).intersect(rect), rect);
      }
      final slogan = tester.getRect(find.text('陪你成长，陪你成家，陪你慢慢变老。'));
      expect(slogan.height, greaterThan(60), reason: '双倍字号应换行，避免整句缩回小字');
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('宽屏横置时田野插画贴齐底边', (tester) async {
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(920, 414);
    client.main();
    await tester.pumpAndSettle();
    final scene = find.image(const AssetImage('assets/fields.png'));
    expect(tester.getBottomRight(scene), const Offset(920, 414));
  });
}

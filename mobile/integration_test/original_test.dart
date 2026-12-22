import 'dart:convert';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:yangyang/features/diary.dart';

import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'accounts.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('同安装从首页选图并离线放大两篇故事', (t) async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    c.listen(identityProvider, (_, _) {});
    final repo = c.read(identityProvider);
    final previous = await repo.diaryOwner();
    final cold =
        previous != null &&
        (await diaryRows(previous)).any((row) => row['body'] == '虚构条纹故事1');
    if (!cold) {
      await testAccount(
        repo,
        Platform.isIOS ? '13900010701' : '13900010702',
        '虚构小禾',
      );
    }
    final owner = (await repo.diaryOwner())!;
    const hashes = [
      '8f31348d02787180153e523bd646b868ae760b5ba833c89a2444a9055e1c691f',
      'cc358fd4755d9dc1d41cdcd0e38d24cf976f69670599fdd767f995c8650edac2',
    ];
    debugPrint('ORIGINAL cold=$cold');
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

    if (cold) {
      await hit(find.text('时光'));
    } else {
      for (var i = 0; i < 2; i++) {
        if (i > 0) await hit(find.text('写日记'));
        final story = '虚构条纹故事$i';
        await hit(find.byType(DropdownButton<String>));
        await hit(find.text('时光日记'));
        await t.enterText(find.byKey(const ValueKey('entryBody')), story);
        FocusManager.instance.primaryFocus?.unfocus();
        await t.pumpAndSettle();

        await hit(find.text('从相册加入一张照片'));
        debugPrint('SELECT $i');
        for (
          var n = 0;
          n < 1500 && find.text('移除所选照片').evaluate().isEmpty;
          n++
        ) {
          await t.pump(const Duration(milliseconds: 100));
        }
        expect(find.text('移除所选照片'), findsOneWidget);
        await hit(find.text('保存到本机'));
        await t.pump(const Duration(seconds: 1));
        expect(find.text(story), findsOneWidget);
      }
    }
    final rows = await diaryRows(owner);
    for (final i in [1, 0]) {
      final row = rows[1 - i];
      expect(row['author'], owner);
      expect(row['body'], '虚构条纹故事$i');
      expect(sha256.convert(base64Decode(row['photo'])).toString(), hashes[i]);
      final card = find.byWidgetPredicate(
        (w) => w is StoryPhoto && w.photo == row['photo'],
      );
      for (var n = 0; n < 10 && card.evaluate().isEmpty; n++) {
        await t.drag(find.byType(ListView).last, const Offset(0, -240));
        await t.pumpAndSettle();
      }
      Finder inside(Finder f) => find.descendant(of: card, matching: f);
      await t.pump(const Duration(seconds: 1));
      await hit(inside(find.text('查看原图')));
      await t.pump(const Duration(seconds: 1));
      await hit(inside(find.text('放大')));
      final viewer = t.widget<InteractiveViewer>(
        inside(find.byType(InteractiveViewer)),
      );
      expect(viewer.transformationController!.value.getMaxScaleOnAxis(), 2);
      final image = t.widget<RawImage>(inside(find.byType(RawImage))).image!;
      expect(image.width, 1024);
      expect(image.height, 768);
      final pixels = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      expect(pixels.getUint32(0), 0xffffffff);
      expect(pixels.getUint32(4), i == 0 ? 0xff4400ff : 0x0055ffff);
      debugPrint('ORIGINAL $i cold=$cold pixels verified');
      await hit(inside(find.text('收起原图')));
    }
  });
}

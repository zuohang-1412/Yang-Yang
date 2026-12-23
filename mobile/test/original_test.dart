import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/diary.dart';
import 'package:yangyang/features/offline_record.dart';

void main() {
  const old =
      'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAUklEQVR4nO3PMQ0AAAgDMLQgDv8OhgQuviY10Mr0q568KgEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQGBywK9kHFpfO54dgAAAABJRU5ErkJggg==';
  testWidgets('原图缺失、校验不符和非法编码均保留正文', (t) async {
    for (final pair in [(null, 'hash'), (old, 'wrong'), ('%%%', null)]) {
      await t.pumpWidget(
        MaterialApp(
          home: Column(
            children: [
              const Text('虚构故事'),
              StoryPhoto(
                key: UniqueKey(),
                photo: pair.$1,
                digest: pair.$2,
                original: true,
                opened: () => fail('失败不能登记访问'),
                active: () => true,
              ),
            ],
          ),
        ),
      );
      await t.pump();
      expect(find.text('虚构故事'), findsOneWidget);
      expect(find.textContaining('原图缺失'), findsOneWidget);
      expect(find.byType(RawImage), findsNothing);
    }
  });
  testWidgets('旧图无需校验字段，访问失效隐藏原图', (t) async {
    var active = true;
    int opens = 0;
    bool original = false;
    Widget page() => MaterialApp(
      home: StoryPhoto(
        photo: old,
        digest: null,
        key: ValueKey(original),
        original: original,
        opened: () => opens++,
        active: () => active,
      ),
    );
    await t.pumpWidget(page());
    await t.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await t.pump();
    expect(find.byType(RawImage), findsOneWidget);
    expect(opens, 0);
    original = true;
    await t.pumpWidget(page());
    await t.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await t.pump();
    expect(opens, 1);
    expect(t.widget<RawImage>(find.byType(RawImage)).image!.width, 64);
    active = false;
    await t.pumpWidget(page());
    expect(find.byType(RawImage), findsNothing);
  });
  test('损坏的原件拒绝解码，缺件纯图不能变成分享内容', () async {
    final row = {...offlineFields('时光日记', '', old), 'body': ''}
      ..remove('photo');
    expect(() => sharedText(row), throwsStateError);
    await expectLater(
      decodePhoto(base64Decode('AAAA'), preview: false),
      throwsA(anything),
    );
  });

  test('窄长图按长边缩小，超限旧图仅看预览', () async {
    final narrow = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAACAACAAAAAA+n3FsAAAAJ0lEQVR42u3BMQEAAADCoPVPbQwfoAAAAAAAAAAAAAAAAAAAAIC3AUAAAAG2eterAAAAAElFTkSuQmCC',
    );
    final wide = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAIAEAAAABCAAAAAC84hSCAAAAH0lEQVR42u3BAQ0AAADCoPdPbQ43oAAAAAAAAACAfwMgAgABNk63HgAAAABJRU5ErkJggg==',
    );
    for (final bytes in [narrow, wide]) {
      final image = await decodePhoto(bytes, preview: true, legacy: true);
      expect((
        image.width,
        image.height,
      ), bytes == narrow ? (1, 320) : (320, 1));
      image.dispose();
    }
    await expectLater(decodePhoto(wide, preview: false), throwsFormatException);
    await expectLater(decodePhoto(wide, preview: true), throwsFormatException);
  });
}

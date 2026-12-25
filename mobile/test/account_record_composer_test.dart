import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/diary.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

const _owner = 'YY0000000001';

class _ComposerAccount extends IdentityRepository {
  _ComposerAccount()
    : super(ApiClient(Transport()), const FlutterSecureStorage());

  @override
  Future<String?> diaryOwner() async => _owner;
}

void main() {
  Future<void> start(
    WidgetTester tester,
    void Function(Map<String, dynamic>) appendRow,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    FlutterSecureStorage.setMockInitialValues({});
    final directory = Directory.systemTemp.createTempSync();
    final messenger = tester.binding.defaultBinaryMessenger;
    const channel = MethodChannel('yangyang/epoch');
    messenger.setMockMethodCallHandler(channel, (_) async => directory.path);
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      directory.deleteSync(recursive: true);
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          identityProvider.overrideWithValue(_ComposerAccount()),
          diaryAppendProvider.overrideWithValue((
            String owner, {
            Map<String, dynamic>? append,
            bool Function()? appendActive,
            String? approval,
            bool checkpoint = false,
            DiaryEdit? edit,
            Map<String, dynamic>? changes,
            bool includeTrash = false,
            String? recordId,
            bool trash = false,
            int trashDays = 30,
          }) async {
            expect(owner, _owner);
            expect(appendActive!(), isTrue);
            appendRow(append!);
            return [];
          }),
        ],
        child: const MaterialApp(home: Diary(embedded: true)),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> select(WidgetTester tester, String type) async {
    await tester.ensureVisible(find.byType(DropdownButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(DropdownButton<String>));
    await tester.pumpAndSettle();
    final option = find.text(type).last;
    await tester.ensureVisible(option);
    await tester.tap(option);
    await tester.pumpAndSettle();
  }

  Future<void> addMedia(WidgetTester tester) async {
    final choose = tester.widget<OutlinedButton>(
      find.byKey(const ValueKey('add-media')),
    );
    await tester.runAsync(choose.onPressed! as Future<void> Function());
    await tester.pumpAndSettle();
  }

  testWidgets('多选视频与照片，保存中断后仅重试剩余项', (tester) async {
    final written = <Map<String, dynamic>>[];
    var failNext = true;
    await start(tester, (entry) {
      if (written.length == 1 && failNext) {
        failNext = false;
        throw StateError('temporary');
      }
      written.add(entry);
    });
    final messenger = tester.binding.defaultBinaryMessenger;
    final closed = <String>[];
    final limits = <int>[];
    const png =
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';
    messenger.setMockMethodCallHandler(clipChannel, (call) async {
      if (call.method == 'pickJournalMedia') {
        limits.add(call.arguments as int);
        if (limits.length == 1) {
          return [
            {'id': 'a', 'size': 20},
            base64Decode(png),
            {'id': 'b', 'size': 30},
          ];
        }
        return [];
      }
      if (call.method == 'closeStagedVideo') {
        closed.add(call.arguments as String);
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(clipChannel, null));
    await select(tester, '照片或视频');
    await addMedia(tester);
    await addMedia(tester);
    expect(limits, [9, 6]);
    expect(written, isEmpty);
    expect(closed, isEmpty);
    expect(find.byIcon(Icons.play_circle_fill_rounded), findsNWidgets(2));
    await tester.enterText(find.byKey(const ValueKey('entryBody')), '散步');
    Future<void> save() async {
      final button = find.text('保存');
      await tester.pumpAndSettle();
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.pumpAndSettle();
    }

    await save();
    expect(written, hasLength(1));
    expect(closed, ['a']);
    expect(find.textContaining('剩余 2 项'), findsOneWidget);
    await save();
    expect(written, hasLength(3));
    expect(closed, ['a', 'b']);
    expect(written.map((e) => e['body']), everyElement('散步'));
    expect((written.first['_stagedClip'] as StagedClip).size, 20);
    expect(written[1]['photo'], png);
    expect(written[1].containsKey('_clip'), isFalse);
    expect((written.last['_stagedClip'] as StagedClip).size, 30);
    expect(written.last['photo'], isNull);
    expect(written.first['occurredAt'], written.last['occurredAt']);
  }, skip: !serverRecordsEnabled);

  testWidgets('已选内容不受无效追加影响，满九项后移除再补选，退出释放全部视频', (tester) async {
    await start(tester, (_) => fail('未点保存'));
    final messenger = tester.binding.defaultBinaryMessenger;
    final closed = <String>[];
    final limits = <int>[];
    final choices = <List<Object>>[
      [
        for (int i = 1; i <= 2; i++) {'id': 'v$i', 'size': 52},
      ],
      [
        {'id': 'invalid-batch', 'size': 66},
        Uint8List(3),
        {'id': 'last', 'size': 97},
      ],
      [
        for (int i = 3; i <= 9; i++) {'id': 'v$i', 'size': 52},
      ],
      [
        {'id': 'replacement', 'size': 23},
      ],
    ];
    messenger.setMockMethodCallHandler(clipChannel, (call) async {
      if (call.method == 'pickJournalMedia') {
        limits.add(call.arguments as int);
        return choices.removeAt(0);
      }
      if (call.method == 'closeStagedVideo') {
        closed.add(call.arguments as String);
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(clipChannel, null));
    await select(tester, '照片或视频');
    await addMedia(tester);
    await addMedia(tester);
    expect(closed, unorderedEquals(['invalid-batch', 'last']));
    expect(find.byIcon(Icons.play_circle_fill_rounded), findsNWidgets(2));
    await addMedia(tester);
    expect(find.byKey(const ValueKey('add-media')), findsNothing);
    expect(find.byIcon(Icons.play_circle_fill_rounded), findsNWidgets(9));
    final remove = find.byTooltip('移除第3项');
    await tester.ensureVisible(remove);
    await tester.pumpAndSettle();
    await tester.tap(remove);
    await tester.pumpAndSettle();
    expect(closed.last, 'v3');
    await addMedia(tester);
    expect(limits, [9, 7, 7, 1]);
    expect(find.byKey(const ValueKey('add-media')), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(
      closed,
      unorderedEquals([
        'invalid-batch',
        'last',
        for (int i = 1; i <= 9; i++) 'v$i',
        'replacement',
      ]),
    );
  }, skip: !serverRecordsEnabled);

  testWidgets('账号版按类型显示字段，约会按私人记录保存', (tester) async {
    final written = <Map<String, dynamic>>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    await start(tester, written.add);
    expect(find.text('仅自己可见，保存后可选择分享。'), findsOneWidget);
    expect(find.text('正文'), findsOneWidget);
    const time = ValueKey('entryTime');
    expect(find.byKey(time), findsOneWidget);
    expect(find.text('发生时间'), findsOneWidget);
    expect(find.text('本篇加入个人备份'), findsNothing);
    expect(find.byTooltip('更多时光选项'), findsNothing);

    await select(tester, '照片或视频');
    expect(find.text('选择照片'), findsNothing);
    expect(find.text('选择视频'), findsNothing);
    expect(find.text('添加照片或视频'), findsOneWidget);
    final closed = <String>[];
    messenger.setMockMethodCallHandler(clipChannel, (call) async {
      if (call.method == 'pickJournalMedia') {
        return [
          {'id': 'one', 'size': 60},
          {'id': 'two', 'size': 42},
        ];
      }
      if (call.method == 'closeStagedVideo') {
        closed.add(call.arguments as String);
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(clipChannel, null));
    await addMedia(tester);
    expect(find.byIcon(Icons.play_circle_fill_rounded), findsNWidgets(2));
    final remove = find.byTooltip('移除第2项');
    await tester.ensureVisible(remove);
    await tester.tap(remove);
    await tester.pumpAndSettle();
    expect(closed, ['two']);
    expect(written, isEmpty);
    expect(find.byIcon(Icons.play_circle_fill_rounded), findsOneWidget);

    await select(tester, '健康');
    expect(closed, ['two']);
    await tester.tap(find.text('继续编辑'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.play_circle_fill_rounded), findsOneWidget);
    await select(tester, '健康');
    await tester.tap(find.text('放弃修改'));
    await tester.pumpAndSettle();
    expect(closed, ['two', 'one']);
    expect(find.text('体温（℃）'), findsOneWidget);
    await select(tester, '账目');
    expect(find.text('支出金额（元）'), findsOneWidget);
    await select(tester, '购物清单');
    expect(find.text('要买的东西'), findsOneWidget);
    await select(tester, '日程');
    expect(find.text('选择日期和时间'), findsOneWidget);
    expect(find.byKey(time), findsOneWidget);
    await select(tester, '约会');
    expect(find.text('约会时间'), findsOneWidget);
    expect(find.byKey(time), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('entryDetail')),
      '虚构的风筝公园',
    );
    await tester.enterText(find.byKey(const ValueKey('entryBody')), '一起放风筝');
    final save = find.text('保存');
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();

    final row = written.single;
    expect(row['date'], isTrue);
    expect(row['place'], '虚构的风筝公园');
    expect(row['body'], '一起放风筝');
    expect(row['backup'], isFalse);
    expect(row['recipients'], isNull);
  }, skip: !serverRecordsEnabled);
}

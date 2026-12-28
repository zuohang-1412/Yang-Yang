import 'dart:convert';

import 'package:crypto/crypto.dart';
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
const _image =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';

class _Account extends IdentityRepository {
  _Account(this.api) : super(api, const FlutterSecureStorage());
  final ApiClient api;

  @override
  Future<String?> diaryOwner() async => _owner;

  @override
  Future<T> authenticated<T>(Future<T> Function(ApiClient, String) request) =>
      request(api, 'current');

  @override
  Future<T> authenticatedOwner<T>(
    String owner,
    Future<T> Function(ApiClient, String) operation,
  ) {
    expect(owner, _owner);
    return authenticated(operation);
  }
}

class _Media extends Transport {
  final date = DateTime.now().toIso8601String();
  final bytes = base64Decode(_image);
  final items = <Map<String, dynamic>>[];
  final reads = <String>[];
  Map<String, dynamic>? stopped;
  Map<String, dynamic>? shared;
  Map<String, dynamic>? checked;
  bool group = false;

  Map<String, dynamic> grant(String asset, {bool sent = false}) => {
    'asset': asset,
    'recipient': sent ? 'peer' : 'me',
    'sender': sent ? 'me' : 'peer',
    'target': sent ? 'other-device' : 'current-device',
    'version': 1,
    'access': 'original',
    'digest': sha256.convert(bytes).toString(),
    'size': bytes.length,
    'kind': 'photo',
    'name': '小林',
    'record': '',
    'time': date,
  };

  bool requestedPhotoTargets = false;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    switch (path) {
      case '/v1/spaces':
        return {
          'items': [
            {
              'familyId': 'family',
              'member': 'me',
              'name': '一家人',
              'names': '小林',
            },
          ],
        };
      case '/v1/life':
        return {
          'items': [],
          'scopes': [
            {
              'account': _owner,
              'member': 'me',
              'family': 'family',
              'session': 'current-device',
              'device': 'ios',
              'name': '一家人',
              'enabled': false,
              'revision': 1,
              'generation': 0,
            },
          ],
        };
      case '/v1/photos/media':
        expect(body, {
          'family': 'family',
          'member': 'me',
          'recall': false,
          'photoTargets': isA<bool>(),
        });
        if (body!['photoTargets'] == true) requestedPhotoTargets = true;
        return {
          'here': 'current-device',
          'items': items,
          'devices': [
            {
              'member': 'peer',
              'target': 'other-device',
              'name': '小林',
              'device': 'ios',
            },
          ],
        };
      case '/v1/photos/sent-preview':
      case '/v1/photos/read':
      case '/v1/photos/videos/read':
        reads.add(body!['kind']);
        if (path == '/v1/photos/videos/read' && body['kind'] != 'preview') {
          if (body['part'] != 0) throw const ApiFailure('unavailable');
          final block = Uint8List(131072);
          return {
            'data': base64Encode(block),
            'size': block.length,
            'digest': sha256.convert(block).toString(),
          };
        }
        return {
          'data': _image,
          'size': bytes.length,
          'digest': sha256.convert(bytes).toString(),
        };
      case '/v1/photos/stop':
        stopped = body;
        items.removeWhere((item) => item['asset'] == body!['asset']);
        return {};
      case '/v1/photos/permissions':
        checked = body;
        return {
          'revision': 'revision',
          'subjects': [
            if (group)
              for (final name in ['豆豆', '弟弟'])
                {
                  'name': name,
                  'key': 'member:family:00000000$name',
                  'eligible': true,
                  'allowed': name == '豆豆',
                },
          ],
        };
      case '/v1/photos/share-record':
        shared = body;
        final result = {
          ...grant(body!['asset'], sent: true),
          'record': body['record'],
          'access': body['access'],
        };
        items.add(result);
        return result;
      default:
        throw const ApiFailure('network');
    }
  }
}

Future<void> _start(
  WidgetTester t,
  _Media service, {
  bool seed = false,
  bool video = false,
}) async {
  FlutterSecureStorage.setMockInitialValues({});
  final directory = createLocalRecordFixture();
  final messenger = t.binding.defaultBinaryMessenger;
  const channel = MethodChannel('yangyang/epoch');
  messenger.setMockMethodCallHandler(channel, (_) async => directory.path);
  addTearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    directory.deleteSync(recursive: true);
  });
  if (video) {
    messenger.setMockMethodCallHandler(clipChannel, (call) async {
      expect(call.method, 'videoCover');
      return service.bytes;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(clipChannel, null));
  }
  if (seed || video) {
    await diaryRows(
      _owner,
      append: {
        'author': _owner,
        'kind': '时光日记',
        'body': '虚构的春游',
        'time': service.date,
        'subject': '自己',
        if (video) ...{
          'video': sha256.convert(service.bytes).toString(),
          'videoBytes': service.bytes.length,
        } else
          'photo': _image,
      },
    );
  }
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        identityProvider.overrideWithValue(_Account(ApiClient(service))),
      ],
      child: MaterialApp(
        home: ForegroundHost(
          unlocked: () => true,
          child: const Diary(embedded: true, initialView: DiaryView.history),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
}

Future<void> _waitForImage(WidgetTester t, String label) async {
  for (var i = 0; i < 30 && find.text(label).evaluate().isEmpty; i++) {
    await t.pump(const Duration(milliseconds: 50));
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  await t.pump(const Duration(milliseconds: 500));
}

void main() {
  testWidgets('旧版照片没有原记录，仍能查看并单独停止分享', (t) async {
    final service = _Media();
    service.items.add({...service.grant('old', sent: true), 'time': ''});
    await _start(t, service);
    await t.tap(find.byTooltip('按分类'));
    await t.pumpAndSettle();
    await t.tap(find.text('相册'));
    await t.pumpAndSettle();
    expect(find.text('画作原件'), findsOneWidget);
    expect(find.textContaining('家人分享 ·'), findsNothing);
    expect(find.text('我分享的'), findsNothing);
    await t.tap(find.byKey(const ValueKey('filter-sharing')));
    await t.pumpAndSettle();
    await t.tap(find.text('我分享的'));
    await t.pumpAndSettle();
    expect(find.text('画作原件'), findsNothing);
    // Legacy uploads have no date. Don't assign them to today.
    expect(find.byKey(const ValueKey('sent-media-old')), findsNothing);
    await t.tap(find.text('查看所有日期'));
    await t.pumpAndSettle();
    expect(find.textContaining('旧版分享'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('sent-media-old')));
    await t.pumpAndSettle();
    expect(find.text('小林'), findsOneWidget);
    await t.tap(find.text('停止分享'));
    await t.pumpAndSettle();
    expect(find.textContaining('手机相册'), findsOneWidget);
    expect(service.stopped, isNull);
    await t.tap(find.text('确认停止分享'));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('sent-media-old')), findsNothing);
    expect(service.stopped?['asset'], 'old');
    expect(service.items, isEmpty);
  }, skip: !serverRecordsEnabled);

  testWidgets('相册的分享筛选区分收发，同一原记录只显示一次', (t) async {
    final service = _Media();
    service.items.add(service.grant('incoming'));
    await _start(t, service, seed: true);
    final id = (await diaryRows(_owner)).single['id'];
    final row = find.byKey(ValueKey('open-moment-$id'));
    Future<void> tap(Finder target) async {
      await t.ensureVisible(target);
      await t.tap(target);
      await t.pumpAndSettle();
    }

    for (final asset in ['one', 'two']) {
      service.items.add({...service.grant(asset, sent: true), 'record': id});
    }
    await t.pump(const Duration(seconds: 9));
    await t.pumpAndSettle();
    await tap(find.byKey(const ValueKey('filter-sharing')));
    await tap(find.text('我分享的'));
    expect(row, findsOneWidget);
    expect(find.byKey(const ValueKey('sent-media-one')), findsNothing);
    expect(find.textContaining('家人分享 ·'), findsNothing);
    await tap(find.byTooltip('按分类'));
    await tap(find.text('相册'));
    expect(find.text('我分享的'), findsOneWidget);
    expect(find.text('1 条'), findsOneWidget);
    await tap(find.byKey(const ValueKey('filter-sharing')));
    await tap(find.text('家人分享'));
    expect(
      find.byKey(const ValueKey('shared-preview-incoming')),
      findsOneWidget,
    );
    expect(find.text('1 条'), findsNothing);
  }, skip: !serverRecordsEnabled);

  testWidgets('仅授权给当前设备的照片能打开，查看期间撤回自动关闭', (t) async {
    final service = _Media();
    service.items.addAll([
      service.grant('photo'),
      {...service.grant('other'), 'target': 'other-device'},
    ]);
    await _start(t, service);
    expect(find.byKey(const ValueKey('shared-preview-other')), findsNothing);
    final preview = find.byKey(const ValueKey('shared-preview-photo'));
    expect(preview, findsOneWidget);
    expect(service.reads, ['preview']);
    await t.tap(preview);
    await _waitForImage(t, '小林分享的照片');
    expect(service.reads, ['preview', 'original']);
    expect(find.text('小林分享的照片'), findsOneWidget);
    final messenger = t.binding.defaultBinaryMessenger;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(clipChannel, (call) async {
      calls.add(call.method);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(clipChannel, null));
    expect(calls, isEmpty);
    await t.tap(find.byTooltip('存到相册'));
    await t.pump();
    expect(calls, ['allowAlbumAdd', 'addGrantedOriginal']);
    service.items.clear();
    await t.tap(find.byTooltip('存到相册'));
    await t.pump();
    expect(calls.where((v) => v == 'addGrantedOriginal'), hasLength(1));
    await t.pump(const Duration(seconds: 3));
    await t.pumpAndSettle();
    expect(find.text('小林分享的照片'), findsNothing);
    expect(preview, findsNothing);
    await t.pump(const Duration(seconds: 8));
    await t.pumpAndSettle();
    expect(preview, findsNothing);
  }, skip: !serverRecordsEnabled);

  for (final access in ['playback', 'original']) {
    testWidgets('共享视频 $access 加载过程中撤回，不再显示封面或尝试播放', (t) async {
      final service = _Media();
      service.items.add({
        ...service.grant('video'),
        'kind': 'video',
        'size': 300000,
        'access': access,
      });
      await _start(t, service);
      final preview = find.byKey(const ValueKey('shared-preview-video'));
      expect(preview, findsOneWidget);
      await t.tap(find.byIcon(Icons.play_circle_fill_rounded));
      await t.pumpAndSettle();
      expect(service.reads, ['preview', access, access]);
      expect(preview, findsNothing);
      expect(find.textContaining('分享可能已停止'), findsOneWidget);
    }, skip: !serverRecordsEnabled);
  }

  testWidgets('仅封面的旧分享不会自动获得播放或下载权限', (t) async {
    final service = _Media();
    service.items.add({
      ...service.grant('cover'),
      'access': 'preview',
      'kind': 'video',
    });
    await _start(t, service);
    expect(find.byIcon(Icons.play_circle_fill_rounded), findsNothing);
    await t.tap(find.byIcon(Icons.videocam_rounded));
    await _waitForImage(t, '对方只分享了封面');
    expect(service.reads, ['preview', 'preview']);
    expect(find.text('对方只分享了封面'), findsOneWidget);
    expect(find.byTooltip('存到相册'), findsNothing);
    await t.tap(find.byType(CloseButton));
    await t.pumpAndSettle();
  }, skip: !serverRecordsEnabled);

  for (final allowDownload in [false, true]) {
    testWidgets('视频默认可播放，允许下载开关为 $allowDownload', (t) async {
      final service = _Media();
      await _start(t, service, video: true);
      final id = (await diaryRows(_owner)).single['id'];
      await t.tap(find.byKey(ValueKey('open-moment-$id')));
      await t.pumpAndSettle();
      await t.ensureVisible(find.text('管理分享'));
      await t.tap(find.text('管理分享'));
      await t.pumpAndSettle();
      final toggle = find.widgetWithText(SwitchListTile, '允许下载');
      expect(t.widget<SwitchListTile>(toggle).value, isFalse);
      await t.tap(find.text('小林'));
      await t.pumpAndSettle();
      if (allowDownload) {
        await t.tap(toggle);
        await t.pumpAndSettle();
      }
      expect(service.shared, isNull);
      await t.tap(find.text('分享给小林'));
      await t.pumpAndSettle();
      expect(service.requestedPhotoTargets, isFalse);
      expect(service.shared?['video'], isTrue);
      expect(
        service.shared?['access'],
        allowDownload ? 'original' : 'playback',
      );
    }, skip: !serverRecordsEnabled);
  }

  Future<_Media> chooseRecipient(WidgetTester t, {bool group = false}) async {
    final service = _Media()..group = group;
    await _start(t, service, seed: true);
    await t.ensureVisible(find.text('虚构的春游'));
    await t.pumpAndSettle();
    await t.tap(find.text('虚构的春游'));
    await t.pumpAndSettle();
    await t.ensureVisible(find.text('管理分享'));
    await t.tap(find.text('管理分享'));
    await t.pumpAndSettle();
    await t.tap(find.text('小林'));
    await t.pumpAndSettle();
    expect(service.shared, isNull);
    await t.tap(find.text('分享给小林'));
    await t.pumpAndSettle();
    expect(service.checked?['recipient'], 'peer');
    expect(service.checked?['target'], 'other-device');
    expect(service.checked?.containsKey('data'), isFalse);
    expect(service.checked?.containsKey('body'), isFalse);
    return service;
  }

  testWidgets('旧记录未显示标记仍按服务端完整名单核对，单方允许不能分享', (t) async {
    final service = await chooseRecipient(t, group: true);
    expect(find.text('豆豆'), findsOneWidget);
    expect(find.text('弟弟'), findsOneWidget);
    expect(
      t
          .widget<FilledButton>(find.widgetWithText(FilledButton, '预览分享内容'))
          .onPressed,
      isNull,
    );
    expect(service.shared, isNull);
  }, skip: !serverRecordsEnabled);

  testWidgets('原记录选择家人后只发送媒体授权，不带正文或原图', (t) async {
    final service = await chooseRecipient(t);
    expect(service.requestedPhotoTargets, isTrue);
    expect(service.checked, service.shared);
    expect(service.shared?['access'], 'preview');
    expect(service.shared?['record'], isNotEmpty);
    expect(service.shared?['recipient'], 'peer');
    expect(service.shared?.containsKey('data'), isFalse);
    expect(service.shared?.containsKey('body'), isFalse);
  }, skip: !serverRecordsEnabled);
}

import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/app/design.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/features/identity/data/local_profile.dart';
import 'package:yangyang/features/identity/presentation/account_screen.dart';
import 'package:yangyang/features/identity/presentation/profile_avatar.dart';

void main() {
  const owner = 'YY0000000001', other = 'YY0000000002';
  const store = FlutterSecureStorage();
  late IdentityRepository repository;
  late List<Request> requests;
  Future<void> bind(String id) async {
    await store.write(key: IdentityRepository.sessionKey, value: id);
    await store.write(
      key: IdentityRepository.bindingKey,
      value: '${sha256.convert(utf8.encode(id))}:$id',
    );
    IdentityRepository.sessionRevision.value++;
  }

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    await bind(owner);
    requests = [];
    var nickname = '小明', avatar = '';
    final client = MockClient((request) async {
      if (request.url.path.endsWith('/age-mode')) {
        return Response(
          jsonEncode({
            'owner': await repository.diaryOwner(),
            'mode': 'ordinary',
            'independent': true,
          }),
          200,
        );
      }
      if (request.url.path == '/v1/me/records/overview' &&
          request.method == 'POST') {
        return Response('{"todayTasks":0,"tasks":[],"recent":[]}', 200);
      }
      if (request.method != 'GET') requests.add(request);
      if (request.url.path.endsWith('/closure/decision')) {
        return Response('{"submitted":true,"report":"ok"}', 200);
      }
      if (request.url.path.endsWith('/nickname')) {
        nickname = jsonDecode(request.body)['nickname'] as String;
      }
      if (request.url.path.endsWith('/family-avatar')) {
        avatar = jsonDecode(request.body)['avatar'] as String;
      }
      return Response.bytes(
        utf8.encode(
          jsonEncode({
            'yangyangId': owner,
            'nickname': nickname,
            if (avatar.isNotEmpty) 'avatar': avatar,
          }),
        ),
        200,
      );
    });
    addTearDown(client.close);
    repository = IdentityRepository(ApiClient(Transport(client)), store);
  });
  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
  }

  Future<void> open(WidgetTester t) async {
    await t.pumpWidget(
      ProviderScope(
        overrides: [identityProvider.overrideWithValue(repository)],
        child: MaterialApp(theme: yangTheme(), home: const AccountScreen()),
      ),
    );
    await t.pumpAndSettle();
    await tap(t, find.byTooltip('个人空间'));
  }

  test('重新打开可读取自己的资料，换号后旧页面无法读写', () async {
    const data = LocalProfile(
      avatar: 'dou',
      bio: '简介',
      city: '城',
      interests: '园艺',
    );
    await repository.saveLocalProfile(owner, data);
    await bind(other);
    expect((await repository.localProfile(other)).bio, isEmpty);
    await expectLater(
      repository.localProfile(owner),
      throwsA(isA<ApiFailure>()),
    );
    await expectLater(
      repository.saveLocalProfile(owner, const LocalProfile()),
      throwsA(isA<ApiFailure>()),
    );
    await bind(owner);
    expect((await repository.localProfile(owner)).interests, '园艺');
    expect(requests, isEmpty);
  });
  test('收到注销成功回执后清理当前账号资料，不影响他人', () async {
    await bind(other);
    const day = '2026-12-26';
    await repository.privateDay(other, day, field: '心情', value: '平静');
    await repository.pickupRule(other, save: 'other');
    await repository.saveLocalProfile(other, const LocalProfile(city: '另一个城市'));
    await bind(owner);
    await repository.saveLocalProfile(owner, const LocalProfile(city: '原城市'));
    expect(await repository.pickupRule(owner), isNull);
    await repository.privateDay(
      owner,
      '2026-12-25',
      field: '运动实际',
      value: '37',
    );
    await repository.privateDay(owner, day, field: '心情', value: '开心');
    await repository.pickupRule(owner, save: 'owner');
    await repository.decideClosure(
      const Decision(ticket: 'fixture', confirmed: true),
    );
    expect(await repository.diaryOwner(), isNull);
    await bind(owner);
    expect(await repository.pickupRule(owner), isNull);
    expect(await repository.privateDay(owner, '2026-12-25'), isEmpty);
    expect(await repository.privateDay(owner, day), isEmpty);
    expect((await repository.localProfile(owner)).city, isEmpty);
    await bind(other);
    expect((await repository.privateDay(other, day))['心情'], '平静');
    expect(await repository.pickupRule(other), 'other');
    expect((await repository.localProfile(other)).city, '另一个城市');
  });
  test('头像拒绝伪造和超过大小限制的文件', () async {
    for (final size in [32, 12 * 1024 * 1024 + 1]) {
      await expectLater(
        readAvatar(XFile.fromData(Uint8List(size), name: 'a.png')),
        throwsFormatException,
      );
    }
  });
  testWidgets('本机照片移除原始尺寸、裁成正方形，只保存预览', (t) async {
    await t.runAsync(() async {
      final bytes = await readAvatar(XFile('assets/journal.png'));
      final codec = await ui.instantiateImageCodec(bytes);
      final image = (await codec.getNextFrame()).image;
      expect(image.width, image.height);
      expect(image.width, lessThanOrEqualTo(288));
      image.dispose();
      codec.dispose();
      await repository.saveLocalProfile(owner, LocalProfile(photo: bytes));
      expect((await repository.localProfile(owner)).photo, bytes);
    });
    expect(requests, isEmpty);
  });
  testWidgets('小屏两倍字号下，编辑、头像选择、取消退出和安全页可操作', (t) async {
    addTearDown(t.view.reset);
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 568);
    t.platformDispatcher.textScaleFactorTestValue = 2;
    await open(t);
    await tap(t, find.text('编辑资料'));
    await tap(t, find.text('更换头像'));
    await tap(t, find.byTooltip('奶奶'));
    await t.pageBack();
    await t.pumpAndSettle();
    expect((await repository.localProfile(owner)).avatar, 'he');
    await tap(t, find.text('退出此设备'));
    await tap(t, find.text('取消'));
    expect(await repository.diaryOwner(), owner);
    await tap(t, find.text('账号与安全'));
    await tap(t, find.text('修改密码'));
    expect(find.text('当前登录密码'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
  testWidgets('预填昵称，保存后只发布昵称和选定的头像', (t) async {
    await open(t);
    await tap(t, find.text('编辑资料'));
    final fields = find.byType(TextField);
    expect(t.widget<TextField>(fields.first).controller!.text, '小明');
    await t.enterText(fields.first, '   ');
    await tap(t, find.text('保存'));
    expect(find.textContaining('1 至 24'), findsOneWidget);
    expect(requests, isEmpty);
    await t.enterText(fields.first, '星星');
    await t.enterText(fields.at(1), '简介');
    await t.enterText(fields.at(2), '城');
    await t.enterText(fields.at(3), '园艺');
    await tap(t, find.text('更换头像'));
    await tap(t, find.byTooltip('豆豆'));
    expect((await repository.localProfile(owner)).avatar, 'he');
    await tap(t, find.text('保存'));
    expect(find.text('星星'), findsOneWidget);
    final changes = requests
        .where((r) => !r.url.path.endsWith('/default'))
        .toList();
    expect(changes.map((r) => r.url.path), [
      '/v1/me/nickname',
      '/v1/me/family-avatar',
    ]);
    expect(jsonDecode(changes[0].body), {'nickname': '星星'});
    expect(jsonDecode(changes[1].body), {'avatar': 'dou', 'photo': ''});
    final data = await repository.localProfile(owner);
    expect(
      [data.avatar, data.bio, data.city, data.interests],
      ['dou', '简介', '城', '园艺'],
    );
    await tap(t, find.text('编辑资料'));
    expect(t.widget<TextField>(fields.at(1)).controller!.text, '简介');
    await bind(other);
    await t.pumpAndSettle();
    expect(find.text('简介'), findsNothing);
  });
  for (final phone in [true, false]) {
    testWidgets('${phone ? '换绑' : '改密'}需明确确认，输入错误不发请求', (t) async {
      await open(t);
      expect(find.text('申请注销账号'), findsNothing);
      await tap(t, find.text('账号与安全'));
      expect(find.text('申请注销账号'), findsOneWidget);
      await tap(t, find.text(phone ? '换绑手机号' : '修改密码'));
      final fields = find.byType(TextField);
      await t.enterText(fields.first, 'old-password');
      await tap(t, find.text('下一步'));
      await t.enterText(fields.first, phone ? '1' : 'new-password');
      if (!phone) await t.enterText(fields.last, 'new-password2');
      await tap(t, find.text('下一步'));
      expect(requests, isEmpty);
      await t.enterText(
        phone ? fields.first : fields.last,
        phone ? '13900000001' : 'new-password',
      );
      await tap(t, find.text('下一步'));
      expect(requests, isEmpty);
      await tap(t, find.text(phone ? '确认换绑' : '确认修改密码'));
      expect(
        requests.single.url.path,
        phone ? '/v1/me/phone' : '/v1/me/password',
      );
      expect(jsonDecode(requests.single.body), {
        'password': 'old-password',
        if (phone) 'phone': '13900000001' else 'newPassword': 'new-password',
      });
    });
  }
}

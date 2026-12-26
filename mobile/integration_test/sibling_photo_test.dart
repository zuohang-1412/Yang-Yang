import 'package:yangyang/features/diary.dart';
import 'package:yangyang/api/client.g.dart' hide Archive;
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:yangyang/features/identity/data/identity_repository.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('相册逐人查询、核权与冷启', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = PhotoTransport();
    addTearDown(link.close);
    final c = ProviderContainer(
      overrides: [
        identityProvider.overrideWithValue(
          IdentityRepository(ApiClient(link), vault),
        ),
      ],
    );
    addTearDown(c.dispose);
    final repo = c.read(identityProvider);
    Future<void> tap(Finder f, String label) async {
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
      await t.pump(const Duration(milliseconds: 400));

      for (var i = 0; i < 60 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(f, findsWidgets, reason: label);
      await Scrollable.ensureVisible(t.element(f.last), alignment: 0.5);
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
      await t.tap(f.last);
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
    }

    Future<void> hit(String label) => tap(find.text(label), label);
    Future<void> see(String text) async {
      for (
        var i = 0;
        i < 100 && find.textContaining(text).evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.textContaining(text), findsWidgets, reason: text);
    }

    const restore = bool.fromEnvironment('READ_BACK');
    const phone = String.fromEnvironment('PHONE');
    const pass = String.fromEnvironment('FIXTURE_PASSWORD');
    expect(Uri.parse(Transport.origin).host, '127.0.0.1');
    expect(const bool.fromEnvironment('ISOLATED_HEALTH_SIMULATOR'), isTrue);
    if (restore) {
      expect(await repo.restore(), isNotNull);
    } else {
      await repo.login(phone, pass);
      final board = await repo.authenticated((api, t) => api.deviceBoard(t));
      if (!board.here.trusted) {
        expect(board.canRecover, isTrue);
        final trusted = await repo.authenticated(
          (api, t) => api.approveDevice(
            DeviceApproval(
              password: pass,
              recover: true,
              code: board.here.code,
            ),
            t,
          ),
        );
        expect(trusted.trusted, isTrue);
      }
    }

    await t.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: const MaterialApp(home: Diary(initialView: DiaryView.history)),
      ),
    );
    await tap(find.byTooltip('按分类'), '分类');
    await hit('相册');
    final tile = find.byWidgetPredicate(
      (w) => w.key.toString().contains('album-'),
    );
    Future<void> open() async {
      await tap(tile, '照片');
      await see('管理分享');
    }

    if (!restore) {
      await open();
      await hit('标记人物');
      for (final kid in ['豆豆', '弟弟']) {
        await tap(find.textContaining('$kid ·'), kid);
        await see('标记 · $kid');
      }
      await hit('完成标记');
      await t.pageBack();
      await t.pumpAndSettle();
    }
    await see('全部人物');
    for (final kid in ['豆豆', '弟弟', '全部人物', '豆豆']) {
      await tap(find.textContaining(kid), kid);
      expect(tile, findsOneWidget);
    }
    await open();
    Future<void> scope() async {
      await hit('管理分享');
      await hit('家人${int.parse(phone.substring(7)) + 1}');
      await hit('核对分享范围');
      await see('逐人核对');
    }

    Future<void> decide(String kid) => tap(
      find.descendant(
        of: find.widgetWithText(ListTile, kid),
        matching: find.byType(TextButton),
      ),
      kid,
    );
    void blocked() {
      expect(
        t
            .widget<FilledButton>(find.widgetWithText(FilledButton, '预览分享内容'))
            .onPressed,
        isNull,
      );
      expect(link.sent, 0);
    }

    await scope();
    if (!restore) {
      await decide('豆豆');
      blocked();
      await decide('弟弟');
      await hit('预览分享内容');
      await see('确认分享预览图');
      expect(link.sent, 0);
    } else {
      expect(find.text('确认分享预览图'), findsNothing);
      await decide('豆豆');
      blocked();
      await decide('豆豆');
      link.revoke = true;
      await hit('预览分享内容');
      await hit('确认分享预览图');
      await see('授权不完整');
      expect(link.sent, 0);
      await scope();
      blocked();
      await decide('豆豆');
      await hit('预览分享内容');
      await hit('确认分享预览图');
      await see('已分享给');
      expect(link.sent, 1);
      await repo.signOut();
      await repo.login(
        const String.fromEnvironment('OTHER_PHONE'),
        const String.fromEnvironment('OTHER_PASSWORD'),
      );
      await t.pumpAndSettle();
      expect(find.textContaining('虚构春游'), findsNothing);
      expect(find.textContaining('标记 ·'), findsNothing);
    }
    await t.pumpWidget(const SizedBox());
  });
}

class PhotoTransport extends Transport {
  bool revoke = false;
  int sent = 0;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    final result = await super.send(method, path, body: body, token: token);
    if (path == '/v1/photos/share-record') sent++;
    if (revoke && path == '/v1/photos/review-record') {
      revoke = false;
      final state = await super.send(
        'POST',
        '/v1/photos/permissions',
        body: body,
        token: token,
      );
      final person = (state['subjects'] as List).singleWhere(
        (s) => s['name'] == '豆豆',
      );
      await super.send(
        'POST',
        '/v1/photos/decision',
        body: {
          'item': body,
          'revision': state['revision'],
          'subject': person['key'],
          'allow': false,
        },
        token: token,
      );
    }
    return result;
  }
}

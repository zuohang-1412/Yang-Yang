import 'package:yangyang/features/reminders.dart' show ReminderRule, alerts;

import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:file_selector/file_selector.dart';
import 'package:yangyang/features/diary.dart';
import 'package:yangyang/features/offline_record.dart';

import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:yangyang/features/diary_store.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'accounts.dart';

// Launch Android first, then iOS. Relaunch both twice offline, then twice online.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // Wait for iOS accessibility initialization before Flutter tracks test handles.
  setUpAll(() => Future<void>.delayed(const Duration(seconds: 3)));
  testWidgets('双端手动同步', (t) async {
    const run = String.fromEnvironment('YY_PAIR', defaultValue: '8723');
    final a = '1390010$run', b = '1390020$run';
    final ios = Platform.isIOS;
    final peer = ios ? '甲甲' : '乙乙';
    final story = '虚构纸船 $run ${Platform.operatingSystem}';
    final bytes = (await rootBundle.load('assets/bud.png')).buffer
        .asUint8List();
    final c = ProviderContainer(
      overrides: [
        photoPickerProvider.overrideWithValue(() async {
          final f = await File('${Directory.systemTemp.path}/example.png')
              .writeAsBytes(bytes);
          return XFile(f.path);
        }),
      ],
    );
    addTearDown(c.dispose);
    c.listen(identityProvider, (_, _) {});
    final repo = c.read(identityProvider);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );

    final marker = 'pair.$run';
    final phase = int.parse(await vault.read(key: marker) ?? '0');
    Future<void> done() async {
      await vault.write(key: marker, value: '${phase + 1}');
      debugPrint('pair phase $phase passed');
    }

    if (phase == 0) await testAccount(repo, ios ? b : a, ios ? '乙乙' : '甲甲');
    Future<void> prepareSync() async {
      await repo.authenticated((api, token) async {
        final board = await api.deviceBoard(token);
        if (board.here.trusted) return;
        expect(board.canRecover, isTrue);
        await api.approveDevice(
          DeviceApproval(
            password: testPassword,
            code: board.here.code,
            recover: true,
          ),
          token,
        );
      });
    }

    if (phase == 0) await prepareSync();
    final owner = (await repo.diaryOwner())!;
    if (phase == 0 && !ios) {
      final client = http.Client();
      addTearDown(client.close);
      final api = ApiClient(Transport(client));
      final author = await testSession(api, b, '乙乙');
      if ((await api.myFamilies(author.token)).items.isEmpty) {
        final invitation = await api.invitePartner(
          PartnerRequest(
            yangyangId: owner,
            requestId: const Uuid().v4(),
            intent: 'new_family',
          ),
          author.token,
        );
        await repo.authenticated(
          (a, t) => a.acceptPartner(
            InvitationAction(invitationId: invitation.invitationId),
            t,
          ),
        );
      }

      await api.signOut(author.token);
    }
    if (phase == 0) {
      await diaryRows(
        owner,
        append: {
          'author': owner,
          'subject': '自己',
          'body': '手填旧事',
          'date': false,
          'backup': false,
          'time': DateTime.now().toIso8601String(),
        },
      );
    }
    final previous = await diaryRows(owner);
    if (phase >= 2) {
      for (final k in recordKinds) {
        final saved = previous.singleWhere((r) => r['body'] == '虚构$k');
        if (k == '影像') expect(base64Decode(saved['photo']), bytes);
        if (k == '购物清单') expect(details(saved), '已购 苹果');
        if (k == '日程') expect(saved['starts'], '2027-02-03 09:30');
        if (k == '健康') expect(saved['temperature'], 36.5);
        if (k == '账目') expect(saved['cents'], 560);
      }
      expect((await todoRows(owner)).single.title, '虚构待办');
    }
    int shown = 0;
    if (phase == 2 || phase == 3) {
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(alerts, (
        call,
      ) async {
        if (call.method == 'show') shown++;
        return true;
      });
    }
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await t.pumpAndSettle();
    Future<void> tap(String s) async {
      final f = find.text(s);
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle();
      await Scrollable.ensureVisible(t.element(f), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    if (phase == 2) {
      for (var i = 0; i < 80 && shown == 0; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(shown, 1);
    }
    await tap('私人日记');
    for (int i = 0; i < 60 && find.byType(TextField).evaluate().isEmpty; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }

    Future<void> hit(Finder f) async {
      for (var i = 0; i < 100 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle();
      await Scrollable.ensureVisible(t.element(f), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    if (phase == 0) {
      await hit(find.text('联网核对同步文字'));
      await hit(find.text('关闭'));
      expect(
        (await repo.authenticated((a, t) => a.lifeBoard(t)))
            .scopes
            .single
            .enabled,
        isFalse,
      );
      await hit(find.text('联网核对同步文字'));
      await hit(find.text('确认本机接收'));
      await hit(find.text('本机已开启接收，仅限之后的新分享'));
    }
    if (phase == 0) {
      await tap('选择家庭成员');
      await hit(find.textContaining('$peer ·').first);
      await t.enterText(find.byType(TextField).last, story);
      {
        expect(find.text('可见范围 · 仅自己'), findsOneWidget);
        await tap('选择接收人');
        await hit(find.textContaining('接收人 · $peer'));
      }
      await hit(find.text('补记发生时间'));
      await t.enterText(
        find.byType(TextFormField),
        '${minuteLabel(DateTime.now()).substring(0, 10)} 00:00',
      );
      await hit(find.text('确定'));
      await hit(find.text('保存到本机'));
      for (
        var i = 0;
        i < 100 && find.text('已加密保存在本机').evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 100));
      }
    }
    await hit(find.widgetWithText(TextButton, '时光'));
    final records = await diaryRows(owner);
    expect(records.last['body'], '手填旧事');
    final row = records.singleWhere((r) => r['body'] == story);
    for (var i = 0; i < 20 && find.text(story).evaluate().isEmpty; i++) {
      await t.drag(find.byType(ListView).last, const Offset(0, -400));
      await t.pumpAndSettle();
    }
    for (var i = 0; i < 50 && find.text(story).evaluate().isEmpty; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    for (var i = 0; i < 5 && find.text('手填旧事').evaluate().isEmpty; i++) {
      await t.drag(find.byType(ListView).last, const Offset(0, -260));
      await t.pumpAndSettle();
    }

    expect(find.text('手填旧事'), findsOneWidget);
    expect(find.text(story), findsOneWidget);

    expect(row['occurredAt'], endsWith('T00:00:00.000'));
    expect(row['recipients'], hasLength(1));
    expect(records.last['recipients'], isNull);
    Future<void> preview() async {
      await hit(find.text('预览生活内容同步').first);
      expect(find.textContaining('本次发送 1 条文字给 1 人'), findsOneWidget);
      expect(find.textContaining(story), findsNWidgets(2));
    }

    if (phase == 0) {
      await preview();
      await hit(find.text('取消'));
      expect(
        (await diaryRows(owner))
            .singleWhere((r) => r['body'] == story)['textPending'],
        isNull,
      );
      expect(
        (await repo.authenticated((a, t) => a.lifeBoard(t))).items,
        isEmpty,
      );
    } else if (phase == 1) {
      await preview();
      await hit(find.text('确认同步'));
      for (
        var i = 0;
        i < 120 && find.textContaining('待发送或核对').evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.textContaining('待发送或核对'), findsOneWidget);
    } else if (phase == 2) {
      expect(row['textPending'], true);
      expect(find.textContaining('待发送或核对'), findsOneWidget);
    } else if (phase == 3) {
      expect(row['textPending'], true);
      for (var attempt = 0; attempt < 2; attempt++) {
        await preview();
        await hit(find.text('确认同步'));
        await t.pumpAndSettle();
        for (
          var i = 0;
          i < 100 &&
              t
                      .widget<TextButton>(
                        find.widgetWithText(TextButton, '预览生活内容同步').first,
                      )
                      .onPressed ==
                  null;
          i++
        ) {
          await t.pump(const Duration(milliseconds: 100));
        }
        for (
          var i = 0;
          i < 100 && find.text('已同步所选文字').evaluate().isEmpty;
          i++
        ) {
          await t.pump(const Duration(milliseconds: 100));
        }
        expect(find.text('已同步所选文字'), findsOneWidget);
        expect(
          (await diaryRows(owner))
              .singleWhere((r) => r['body'] == story)['textPending'],
          isNull,
        );
      }
    } else {
      await hit(find.widgetWithText(TextButton, '时光'));
      await hit(find.text('联网核对同步文字'));
      for (var i = 0; i < 100 && find.text('生活内容同步').evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(
        find.textContaining('虚构纸船 $run ${ios ? 'android' : 'ios'}'),
        findsOneWidget,
      );
      final items = (await repo.authenticated((a, t) => a.lifeBoard(t))).items;
      expect(items, hasLength(2));
      expect(items.every((e) => e.content.contains('T00:00:00.000')), true);
      final incoming = items.singleWhere((e) => e.incoming);
      expect(
        DateTime.tryParse(incoming.content.split(' · ').last.split('\n').first),
        isNotNull,
      );
      expect(items.where((e) => e.incoming), hasLength(1));
      expect(items.any((e) => e.content == '手填旧事'), false);
    }
    if (phase == 1) {
      for (final k in recordKinds) {
        await hit(find.widgetWithText(TextButton, '写日记'));
        if (k != '日记') {
          await hit(find.byType(DropdownButton<String>));
          await hit(find.text(k).last);
        }
        if (k == '影像') {
          await hit(find.text('选择本机图片'));
          for (
            var i = 0;
            i < 100 &&
                t.widget<TextField>(find.byType(TextField).last).enabled !=
                    true;
            i++
          ) {
            await t.pump(const Duration(milliseconds: 100));
          }
          expect(find.byType(Image), findsWidgets);
        }
        final input = {
          '健康': '36.5',
          '账目': '5.60',
          '购物清单': '苹果',
          '日程': '2027-02-03 09:30',
        }[k];
        if (input != null) {
          await t.enterText(find.byKey(const ValueKey('entryDetail')), input);
          await t.pumpAndSettle();
        }
        final field = find.byKey(const ValueKey('entryBody'));
        await hit(field);
        await t.enterText(field, '虚构$k');
        await t.pumpAndSettle();
        expect(t.widget<TextField>(field).controller!.text, '虚构$k');
        await hit(find.text('保存到本机'));
        for (
          var i = 0;
          i < 80 && (await diaryRows(owner)).first['body'] != '虚构$k';
          i++
        ) {
          await t.pump(const Duration(milliseconds: 100));
        }
        expect((await diaryRows(owner)).first['body'], '虚构$k');
        await t.pumpAndSettle();
        if (k == '购物清单') {
          await hit(find.text('苹果'));
          await t.pumpAndSettle();
        }
        debugPrint('offline $k saved');
      }
      await hit(find.widgetWithText(TextButton, '待办'));
      await t.enterText(find.byType(TextField).first, '虚构待办');
      await hit(find.text('保存待办'));
      await hit(find.text('已保存到本机'));
      await todoDue(
        owner,
        (await todoRows(owner)).single.id,
        DateTime.now().millisecondsSinceEpoch - 60000,
        () async => await repo.diaryOwner() == owner,
      );
      final due = ReminderRule()
        ..enabled = true
        ..personal = true
        ..start = 0
        ..end = 0
        ..check = 0;
      await vault.write(
        key: 'reminders.v1.$owner',
        value: jsonEncode({
          'rules': [ReminderRule(), due, ReminderRule()],
          'seen': [],
        }),
      );
    }
    if (phase == 4) {
      final board = await repo.authenticated((a, t) => a.lifeBoard(t));
      expect(
        board.items.singleWhere((e) => !e.incoming).content,
        sharedText(row),
      );
    }
    await done();
  });
}

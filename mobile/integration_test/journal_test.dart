import 'dart:ui' as ui;
import 'dart:convert';

import 'package:yangyang/features/diary.dart';
import 'package:yangyang/features/offline_record.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/family_space.dart';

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
  testWidgets('从首页写时光日记并单独回看', (t) async {
    var full = false;
    final c = ProviderContainer(
      overrides: [
        diaryAppendProvider.overrideWithValue((
          owner, {
          append,
          appendActive,
          approval,
          recordId,
          edit,
          changes,
          trash = false,
          trashDays = 30,
          includeTrash = false,
          checkpoint = false,
        }) {
          var calls = 0;
          return diaryRows(
            owner,
            append: append,
            appendActive: () {
              if (full && ++calls == 2) {
                throw const FileSystemException(
                  'disk full',
                  '',
                  OSError('No space', 28),
                );
              }
              return appendActive?.call() ?? true;
            },
            approval: approval,
            recordId: recordId,
            edit: edit,
            changes: changes,
            trash: trash,
            trashDays: trashDays,
            includeTrash: includeTrash,
          );
        }),
      ],
    );
    addTearDown(c.dispose);
    c.listen(identityProvider, (_, _) {});
    final repo = c.read(identityProvider);
    await testAccount(
      repo,
      Platform.isIOS ? '13900011201' : '13900011202',
      '虚构小禾',
    );
    final owner = (await repo.diaryOwner())!;
    final api = ApiClient(Transport());
    final partner = await testSession(
      api,
      Platform.isIOS ? '13900011203' : '13900011204',
      '小禾',
    );
    if ((await api.myFamilies(partner.token)).items.isEmpty) {
      final invite = await api.invitePartner(
        PartnerRequest(
          yangyangId: owner,
          requestId: const Uuid().v4(),
          intent: 'new_family',
        ),
        partner.token,
      );
      await repo.authenticated(
        (a, t) => a.acceptPartner(
          InvitationAction(invitationId: invite.invitationId),
          t,
        ),
      );
    }
    await api.signOut(partner.token);
    const peopleTest = bool.fromEnvironment('PEOPLE_TEST');
    if (peopleTest) {
      await repo.authenticated((a, t) async {
        final count = (await a.myRosters(t)).items.single.people
            .where((p) => p.name == '苗苗')
            .length;
        for (var i = count; i < 2; i++) {
          final h = (await a.myFamilies(t)).items.single;
          if (i > 0) await Future<void>.delayed(const Duration(seconds: 1));
          final consent = await a.checkChildRegistration(
            RosterCheck(familyId: h.familyId, rosterVersion: h.rosterVersion),
            t,
          );
          await a.registerChild(
            ChildRequest(
              familyId: h.familyId,
              rosterVersion: h.rosterVersion,
              requestId: const Uuid().v4(),
              consentId: consent.consentId,
              nickname: '苗苗',
              parentRole: 'mother',
            ),
            t,
          );
        }
      });
    }
    final story =
        '${peopleTest ? '虚构双胞胎合影' : '虚构领证日'} ${DateTime.now().microsecondsSinceEpoch}';
    await diaryRows(
      owner,
      append: {
        'author': owner,
        'body': '虚构日常',
        'subject': '自己',
        'time': DateTime.now().toIso8601String(),
        'date': false,
        'backup': false,
      },
    );
    if (peopleTest) {
      final h = await repo.authenticated(
        (a, t) async => (await a.myRosters(t)).items.single,
      );
      final labels = journalLabels({
        for (final p in h.people)
          memberKey(h.familyId, p.ref): '${p.name} · ${h.name}',
      });
      for (final p in h.people.where((p) => p.name == '苗苗')) {
        final k = memberKey(h.familyId, p.ref);
        await diaryRows(
          owner,
          append: {
            'author': owner,
            'body': '去年$k',
            'subject': '自己',
            'kind': '时光日记',
            'time': DateTime.now().toIso8601String(),
            'occurredAt': '2023-02-01T00:00:00',
            'journalFamily': h.familyId,
            'journalPeople': {k: labels[k]},
          },
        );
      }
    }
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
    await hit(find.byType(DropdownButton<String>));
    await hit(find.text('时光日记'));
    await t.enterText(find.byKey(const ValueKey('entryBody')), story);
    FocusManager.instance.primaryFocus?.unfocus();
    await t.pumpAndSettle();
    const fixture =
        'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAUklEQVR4nO3PMQ0AAAgDMLQgDv8OhgQuviY10Mr0q568KgEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQGBywK9kHFpfO54dgAAAABJRU5ErkJggg==';
    const picker = '从相册加入一张照片';
    if (peopleTest) {
      await hit(find.text('补记发生时间'));
      await t.enterText(find.byType(TextFormField).last, '2024-02-29 23:59');
      await hit(find.text('确定'));
    }
    String? pair;
    if (peopleTest) {
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder)
        ..drawColor(const ui.Color(0xffefffff), ui.BlendMode.src);
      final paragraph =
          (ui.ParagraphBuilder(
              ui.ParagraphStyle(fontSize: 48),
            )..addText('👧👦')).build()
            ..layout(const ui.ParagraphConstraints(width: 160));
      canvas.drawParagraph(paragraph, const Offset(8, 8));
      final image = await recorder.endRecording().toImage(160, 80);
      pair = base64Encode(
        (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer
            .asUint8List(),
      );
      image.dispose();
      if (const bool.fromEnvironment("TRASH_TEST")) pair = fixture;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('yangyang/reminders');
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => base64Decode(pair!),
      );
      try {
        await hit(find.text(picker));
      } finally {
        messenger.setMockMethodCallHandler(channel, null);
      }
    }
    if (const bool.fromEnvironment('PHOTO_TEST')) {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('yangyang/reminders');
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => throw PlatformException(code: 'read'),
      );
      try {
        await hit(find.text(picker));
        await t.pump(const Duration(milliseconds: 500));
        expect(find.text(story), findsOneWidget);
        expect(find.text('移除所选照片'), findsNothing);
        await t.enterText(find.byKey(const ValueKey('entryBody')), story);
        FocusManager.instance.primaryFocus?.unfocus();
        await t.pumpAndSettle();
      } finally {
        messenger.setMockMethodCallHandler(channel, null);
      }
      for (final cancel in [true, false]) {
        await hit(find.text(picker));
        debugPrint(cancel ? 'PHOTO_CANCEL' : 'PHOTO_SELECT');
        for (var i = 0; i < 900; i++) {
          await t.pump(const Duration(milliseconds: 100));
          if (find.widgetWithText(TextButton, picker).evaluate().isEmpty) {
            continue;
          }
          if (t
                  .widget<TextButton>(find.widgetWithText(TextButton, picker))
                  .onPressed !=
              null) {
            break;
          }
        }
        expect(find.text('移除所选照片'), cancel ? findsNothing : findsOneWidget);
        expect((await diaryRows(owner)).first['body'], '虚构日常');
      }
    }
    if (const bool.fromEnvironment('PHOTO_TEST')) {
      final before = (await diaryRows(owner)).length;
      full = true;
      await hit(find.text('保存到本机'));
      await t.pump(const Duration(seconds: 1));
      full = false;
      expect((await diaryRows(owner)).length, before);
      expect(
        t
            .widget<TextField>(find.byKey(const ValueKey('entryBody')))
            .controller!
            .text,
        story,
      );
    }
    await hit(find.text('保存到本机'));
    for (var i = 0; i < 60 && find.text('我的时光').evaluate().isEmpty; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.text(story), findsOneWidget);
    expect(find.text('虚构日常'), findsNothing);
    final row = (await diaryRows(owner)).first;
    if (const bool.fromEnvironment('PHOTO_TEST')) expect(row['photo'], fixture);
    expect(row['author'], owner);
    expect(row['kind'], '时光日记');
    if (!peopleTest) expect(row['occurredAt'], row['time']);
    expect(row['recipients'], isNull);
    if (peopleTest) {
      await hit(find.text('标记人物').first);
      Future<void> settle() async {
        await t.pump(const Duration(milliseconds: 500));
        await t.pumpAndSettle();
      }

      await settle();
      final kids = find.descendant(
        of: find.byType(FilterChip),
        matching: find.textContaining('苗苗 ·'),
      );
      expect(kids, findsNWidgets(2));
      for (var i = 0; i < 2; i++) {
        await hit(kids.at(i));
        await settle();
      }
      final tagged = (await diaryRows(owner)).first;
      expect(tagged['id'], row['id']);
      expect(tagged['recipients'], isNull);
      expect(tagged['photo'], pair);
      expect(tagged['version'], row['version']);
      expect(tagged['peopleRevision'], 2);
      expect(tagged['textPending'], isNull);
      expect(sharedText(tagged), sharedText(row));
      final keys = journalPeople(tagged).keys;
      expect(keys, hasLength(2));
      await hit(find.text('完成标记'));
      await hit(find.text('切换家庭'));
      await hit(find.byType(SimpleDialogOption).first);
      await settle();
      await hit(find.text('时光'));
      expect(find.textContaining('切换家庭 ·'), findsOneWidget);
      expect(find.text(story), findsOneWidget);
      await hit(find.byType(DropdownButton<int>).first);
      await hit(find.text('2024年'));
      await hit(find.byType(DropdownButton<int>).last);
      await hit(find.text('2月'));
      expect(find.text('2024年2月 · 1 篇'), findsOneWidget);
      for (final k in keys) {
        await hit(
          find.widgetWithText(ChoiceChip, '标记 · ${journalPeople(tagged)[k]}'),
        );
        expect(find.text(story), findsOneWidget);
      }
      await hit(find.byType(DropdownButton<int>).first);
      await hit(find.text('2023年'));
      expect(find.text('2023年2月 · 1 篇'), findsOneWidget);
      expect(find.text(story), findsNothing);
      expect(find.text('去年${keys.last}'), findsOneWidget);
      expect(find.text('去年${keys.first}'), findsNothing);
      await hit(find.text('全部对象'));
      expect(find.text('2023年2月 · 2 篇'), findsOneWidget);
      await hit(
        find.widgetWithText(
          ChoiceChip,
          '标记 · ${journalPeople(tagged)[keys.last]}',
        ),
      );
      await hit(find.byType(DropdownButton<int>).last);
      await hit(find.text('3月'));
      expect(find.text(story), findsNothing);
      await hit(find.text('清除年月'));
      expect(find.text('去年${keys.first}'), findsNothing);
      expect(find.text(story), findsOneWidget);
      await hit(find.text('全部对象'));
      expect(find.text(story), findsOneWidget);
      await hit(find.byTooltip('取消标记').first);
      await settle();
      final after = (await diaryRows(owner)).first;
      expect(journalPeople(after).keys.toSet(), {keys.last});
      expect(after['photo'], pair);
      expect(after['id'], row['id']);
      if (const bool.fromEnvironment('TRASH_TEST')) {
        final remove = find.byKey(ValueKey('remove-${after['id']}'));
        await hit(remove);
        await hit(find.text('取消'));
        expect(find.text(story), findsOneWidget);
        await hit(remove);
        await hit(find.text('确认删除'));
        await settle();
        expect(remove, findsNothing);
        Future<void> bottom() async {
          await t.drag(find.byType(ListView).last, const Offset(0, -1800));
          await settle();
        }

        await bottom();
        await hit(find.text('本机回收站'));
        expect(find.textContaining('到期 '), findsWidgets);
        await hit(find.text('恢复'));
        await settle();
        expect((await diaryRows(owner)).first['id'], after['id']);
        await t.drag(find.byType(ListView).last, const Offset(0, 1800));
        await settle();
        await hit(find.text('查看原图'));
        expect(find.text('收起原图'), findsOneWidget);
        await hit(remove);
        await hit(find.text('30 天'));
        await hit(find.text('7 天'));
        await hit(find.text('确认删除'));
        await settle();
        await bottom();
        if (find.text('永久删除').evaluate().isEmpty) await hit(find.text('本机回收站'));
        await hit(find.text('永久删除'));
        await hit(find.text('取消'));
        await hit(find.text('永久删除'));
        await hit(find.text('确认永久清除'));
        await settle();
        expect(
          (await diaryRows(
            owner,
            includeTrash: true,
          )).any((r) => r['id'] == after['id']),
          isFalse,
        );
        return;
      }
      await t.drag(find.byType(ListView).last, const Offset(0, 900));
      await settle();
      await hit(find.byType(DropdownButton<int>).first);
      expect(find.text('2023年'), findsWidgets);
      IdentityRepository.sessionRevision.value++;
      await settle();
      expect(find.text('2023年'), findsNothing);
      expect(find.text(story), findsNothing);
      expect(find.textContaining('苗苗'), findsNothing);
      return;
    }
    await hit(find.text('筛选'));
    await hit(find.text('只看时光日记'));
    if (find.text('虚构日常').evaluate().isEmpty) {
      await t.drag(find.byType(ListView).last, const Offset(0, -320));
      await t.pumpAndSettle();
    }
    expect(find.text('虚构日常'), findsWidgets);
    await hit(find.text('写日记'));
    await hit(find.byType(DropdownButton<String>));
    await hit(find.text('时光日记'));
    await hit(find.text('选择接收人'));
    await hit(find.textContaining('接收人 · 小禾'));
    await hit(find.text('补记发生时间'));
    await t.enterText(find.byType(TextFormField).last, '2020-05-20 08:30');
    await hit(find.text('确定'));
    await t.enterText(find.byKey(const ValueKey('entryBody')), '补记$story');
    FocusManager.instance.primaryFocus?.unfocus();
    await t.pumpAndSettle();
    await hit(find.text('保存到本机'));
    for (var i = 0; i < 80 && find.text('我的时光').evaluate().isEmpty; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    final saved = (await diaryRows(owner)).first;
    expect(saved['body'], '补记$story');
    expect(saved['author'], owner);
    expect(saved['occurredAt'], startsWith('2020-05-20T08:30'));
    final recipient = (saved['recipients'] as List).single;
    expect(recipient['name'], '小禾');
    expect(saved['journalFamily'], recipient['family']);
    expect(saved['textPending'], isNot(true));
    expect(inFamily(saved, recipient['family']), isTrue);
    expect(inFamily(saved, 'other'), isFalse);
    expect(inFamily(saved, null), isTrue);
    for (final failure in [
      const FileSystemException('disk full', '', OSError('No space', 28)),
      StateError('interrupted'),
    ]) {
      final count = (await diaryRows(owner)).length;
      var writes = 0;
      await expectLater(
        diaryRows(
          owner,
          append: {...row, 'photo': fixture}..remove('id'),
          appendActive: () {
            if (++writes == 2) throw failure;
            return true;
          },
        ),
        throwsA(same(failure)),
      );
      expect((await diaryRows(owner)).length, count);
      expect((await diaryRows(owner)).first['id'], saved['id']);
    }
    var checks = 0;
    await expectLater(
      diaryRows(
        owner,
        append: {'author': owner, 'body': '过期'},
        appendActive: () => ++checks == 1,
      ),
      throwsStateError,
    );
    expect((await diaryRows(owner)).first['body'], '补记$story');
    expect(await diaryRows('fictional-other-107'), isEmpty);
    final pure = {...saved, 'body': '', 'photo': fixture}..remove('id');
    await diaryRows(owner, append: pure);
    final restored = (await diaryRows(owner)).first;
    expect(restored['photo'], fixture);
    expect(restored['body'], '');
    expect(restored['textPending'], isNot(true));
    expect(() => sharedText(restored), throwsStateError);
    expect(sharedText(row), isNot(contains(fixture)));
  });
}

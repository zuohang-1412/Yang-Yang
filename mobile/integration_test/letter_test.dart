import 'package:yangyang/features/reminders.dart' show vault;
import 'package:yangyang/features/diary.dart';
import 'package:yangyang/features/diary_store.dart' show serverRecordsEnabled;
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/yangyang_app.dart';

import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Local extends IdentityRepository {
  _Local() : super(ApiClient(Transport()), const FlutterSecureStorage());
  @override
  Future<Profile?> restore() async =>
      Profile(yangyangId: owner, nickname: '虚构禾禾');
  final owner = const String.fromEnvironment('LETTER_RUN').isNotEmpty
      ? 'fixture-letter-${const String.fromEnvironment("LETTER_RUN")}'
      : 'fixture-${DateTime.now().microsecondsSinceEpoch}';
  @override
  Future<String?> diaryOwner() async => owner;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('首页铃铛与个人时光', (t) async {
    final repo = _Local();
    final restart =
        const String.fromEnvironment('LETTER_RUN').isNotEmpty &&
        await vault.read(key: letterScope(repo.owner, null, null)) != null;
    var now = restart ? DateTime(2028, 3, 1) : DateTime(2028, 2, 28);
    final c = ProviderContainer(
      overrides: [
        letterClock.overrideWithValue(() => now),
        identityProvider.overrideWithValue(repo),
      ],
    );
    addTearDown(c.dispose);
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await t.pumpAndSettle();
    Future<void> hit(String label) async {
      final f = find.text(label);
      for (var i = 0; i < 60 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(f, findsWidgets, reason: label);
      await Scrollable.ensureVisible(t.element(f.last), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(f.last);
      await t.pump(const Duration(milliseconds: 450));
      await t.pumpAndSettle();
    }

    if (!restart) {
      await hit('时光');
      if (serverRecordsEnabled) {
        await t.tap(find.byKey(const ValueKey('quick-add')));
        await t.pumpAndSettle();
        await t.tap(find.byKey(const ValueKey('create-letter')));
        await t.pumpAndSettle();
      } else {
        await t.tap(find.byTooltip('更多时光选项'));
        await t.pumpAndSettle();
        await hit('未来的信');
      }
      Future<void> fill(String key, String value) async {
        final f = find.byKey(Key(key));
        await Scrollable.ensureVisible(t.element(f), alignment: 0.5);
        await t.pumpAndSettle();
        await t.tap(f);
        await t.pumpAndSettle();
        await t.enterText(f, value);
        await t.pumpAndSettle();
        FocusManager.instance.primaryFocus?.unfocus();
        await t.pumpAndSettle();
      }

      await fill('letter-body', '虚构信116');
      await hit('选择拆信日期');
      await hit('确定');
      await hit('封存信件');
      await fill('letter-body', '虚构同日');
      await hit('选择拆信日期');
      await hit('确定');
      await hit('封存信件');
      await hit('改期');
      await t.tap(find.byIcon(Icons.chevron_right).last);
      await t.pumpAndSettle();
      await hit('1');
      await hit('确定');
      expect(find.text('2028年3月1日'), findsOneWidget);
      await hit('确认改期');
      await t.pumpAndSettle();
      expect(find.text('虚构信116'), findsNothing);
      expect(find.text('拆阅'), findsNothing);
      expect(find.text('2028年3月1日'), findsOneWidget);
      expect(find.text('第1封 · 封存'), findsOneWidget);
      await hit('撤销信件');
      await hit('确认撤销第1封并清除正文');
      await t.pump(const Duration(milliseconds: 500));
      expect(find.text('第2封 · 封存'), findsOneWidget);
      if (const String.fromEnvironment('LETTER_RUN').isNotEmpty) {
        debugPrint('LETTER_SEALED');
        return;
      }
      now = DateTime(2028, 3, 1);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      await hit('首页');
    }
    for (
      var i = 0;
      i < 80 && find.byTooltip('提醒与免打扰').evaluate().isEmpty;
      i++
    ) {
      await t.pump(const Duration(milliseconds: 100));
    }
    await t.pump(const Duration(seconds: 1));
    await t.tap(find.byTooltip('提醒与免打扰'));
    await t.pumpAndSettle();
    await hit('有信到期，前往个人时光');
    await hit('有一封未来的信可以拆阅');
    await hit('拆阅');
    expect(find.text('虚构同日'), findsNothing);
    await hit('确认本人拆阅');
    await t.pump(const Duration(seconds: 1));
    expect(find.text('虚构同日'), findsOneWidget);
    await hit('收起信纸');
    debugPrint('LETTER_OPENED');
    expect(find.textContaining('已撤回'), findsOneWidget);
  });
}

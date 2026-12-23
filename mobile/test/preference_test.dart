import 'package:flutter/services.dart';

import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/preference.dart';
import 'package:yangyang/features/legacy_preferences.dart';

void main() {
  testWidgets('清理旧版记忆只处理已核对的本人范围，账号变化时不继续', (t) async {
    const first = LegacyPreferences('YY0000000001', 'personal');
    const second = LegacyPreferences('YY0000000002', 'personal');
    const home = LegacyPreferences('YY0000000001', 'home');
    FlutterSecureStorage.setMockInitialValues({
      first.keyFor(0): 'old',
      first.keyFor(4): 'expired',
      second.keyFor(0): 'other',
      home.keyFor(0): 'family',
    });
    var renewed = 0;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (call) async {
        renewed++;
        return call.arguments['token'];
      },
    );
    await expectLater(first.clear(() async => false), throwsStateError);
    expect(renewed, 0);
    expect(await first.clear(() async => true), 2);
    expect(renewed, 2);
    expect(await first.clear(() async => true), 0);
    expect(
      await LegacyPreferences.storage.read(key: second.keyFor(0)),
      'other',
    );
    expect(await LegacyPreferences.storage.read(key: home.keyFor(0)), 'family');
  });
  testWidgets('清空预览、变更、撤权、部分失败与旧快照', (t) async {
    FlutterSecureStorage.setMockInitialValues({});
    var failAt = -1;
    final epochs = <String, String>{};
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (call) async {
        final id = call.arguments['id'] as String;
        if (call.arguments['token'] != null) {
          if (--failAt == 0) throw PlatformException(code: "failed");
          epochs[id] = call.arguments['token'] as String;
        }
        return epochs[id];
      },
    );
    var eligible = true;
    var now = DateTime.utc(2026);
    Future<void> tap(String s) async {
      await t.tap(find.text(s));
      await t.pumpAndSettle();
    }

    Future<void> open(String owner, String home, {bool adult = true}) async {
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PreferenceBox(
              key: UniqueKey(),
              owner: owner,
              space: home,
              label: home,
              check: () async => adult && eligible,
              clock: () => now,
            ),
          ),
        ),
      );
      await tap('我的偏好');
    }

    Future<void> choose(String name) async {
      await t.tap(find.textContaining('切换类别'));
      await t.pumpAndSettle();
      await tap(name);
    }

    const store = FlutterSecureStorage();
    for (final pair in ['B1', 'A2', 'A1']) {
      await open(pair[0], pair[1]);
      await t.enterText(find.byType(TextField), '晨跑');
      await t.pumpAndSettle();
      await tap('保存 7 天');
      await tap('确认保存在本机');
    }
    await choose('阶段目标');
    await t.enterText(find.byType(TextField), '阅读');
    await t.pumpAndSettle();
    await tap('保存 7 天');
    await tap('确认保存在本机');
    await choose('家庭习惯');
    await t.enterText(find.byType(TextField), '早睡');
    await t.pumpAndSettle();
    await tap('保存 7 天');
    await tap('确认保存在本机');
    final stored = Map.of(await store.readAll());
    for (final space in ['1', '2']) {
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PreferenceBox(
              key: UniqueKey(),
              owner: 'A',
              space: space,
              label: space,
              permissionsOnly: true,
              clock: () => now,
              check: () async => true,
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.textContaining('个人偏好 · 本人已确认 · 安排建议 · 至'), findsOneWidget);
      expect(
        find.textContaining('阶段目标'),
        space == '1' ? findsOneWidget : findsNothing,
      );
      expect(find.textContaining('晨跑'), findsNothing);
      expect(await store.readAll(), stored);
    }
    final savedTime = now;
    now = now.add(const Duration(days: 7));
    await t.pump(const Duration(days: 7));
    await t.pumpAndSettle();
    expect(find.textContaining('本人已确认'), findsNothing);
    expect(find.textContaining('暂无有效偏好授权'), findsOneWidget);
    expect(await store.readAll(), stored);
    now = savedTime;
    await open('A', '1');
    await choose('家庭习惯');
    const missing = 'yangyang.development.preference.A.1.c3';
    final lost = await store.read(key: missing);
    expect(lost, isNotNull);
    await store.delete(key: missing);
    final before = Map.of(await store.readAll());
    const key = 'yangyang.development.preference.A.1';
    await tap('清空记忆');
    await tap('取消');
    expect(await store.readAll(), before);
    await tap('清空记忆');
    await store.write(key: key, value: before[key]!.replaceAll('晨跑', '散步'));
    await tap('确认清空');
    expect((await store.readAll()).length, 4);
    await tap('清空记忆');
    eligible = false;
    await tap('确认清空');
    expect((await store.readAll()).length, 4);
    eligible = true;
    await open('A', '1');
    await tap('清空记忆');
    failAt = 2;
    await tap('确认清空');
    expect(find.textContaining('未全部清空'), findsOneWidget);
    expect((await store.readAll()).length, 3);
    await store.write(key: 'fixture.record', value: '阅读原文');
    await store.write(key: 'fixture.schedule', value: '周二已确认');
    await tap('无法核对本机偏好，请重试。');
    await tap('清空记忆');
    await tap('确认清空');
    expect(await store.read(key: 'fixture.record'), '阅读原文');
    expect(await store.read(key: 'fixture.schedule'), '周二已确认');
    expect(await store.read(key: '$key.c2'), isNull);
    FlutterSecureStorage.setMockInitialValues({...before, missing: lost!});
    await open('A', '1');
    expect(
      await store.readAll(),
      Map.of(before)
        ..remove(key)
        ..remove('$key.c2'),
    );
  });

  testWidgets('仅本人确认后保存，家庭和账号隔离，代记及儿童不可保存，到期清除', (t) async {
    FlutterSecureStorage.setMockInitialValues({});
    final epochs = <String, String>{};
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (call) async {
        final id = call.arguments['id'] as String;
        if (call.arguments['token'] != null) {
          epochs[id] = call.arguments['token'] as String;
        }
        return epochs[id];
      },
    );
    var eligible = true;
    var now = DateTime.utc(2026);
    Future<void> tap(String s) async {
      await t.tap(find.text(s));
      await t.pumpAndSettle();
    }

    Future<void> open(String owner, String home, {bool adult = true}) async {
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PreferenceBox(
              key: UniqueKey(),
              owner: owner,
              space: home,
              label: home,
              check: () async => adult && eligible,
              clock: () => now,
            ),
          ),
        ),
      );
      await tap('我的偏好');
    }

    Future<void> choose(String name) async {
      await t.tap(find.textContaining('切换类别'));
      await t.pumpAndSettle();
      await tap(name);
    }

    await open('A', '1');
    for (final name in ['阶段目标', '临时记忆']) {
      await choose(name);
      await t.enterText(find.byType(TextField), '我喜欢$name');
      await t.pumpAndSettle();
      await tap('仅本次使用');
    }
    expect(await const FlutterSecureStorage().readAll(), isEmpty);
    await tap('核对阶段目标');
    await tap('保存 1 天');
    await tap('确认保存在本机');
    expect(find.textContaining('已记住：我喜欢阶段目标'), findsOneWidget);
    expect(find.text('核对临时记忆'), findsOneWidget);
    expect(find.text('查看阶段目标'), findsOneWidget);
    eligible = false;
    await tap('核对临时记忆');
    expect(find.textContaining('我喜欢'), findsNothing);
    expect(find.text('核对临时记忆'), findsNothing);
    eligible = true;
    await open('A', '1');
    expect(find.text('待确认'), findsNothing);
    await tap('查看阶段目标');
    await tap('调整范围和期限');
    await tap('仅查看');
    await tap('改为 7 天');
    await tap('取消');
    expect(find.text('生成新建议'), findsOneWidget);
    await tap('忘记偏好');
    await tap('确认忘记');
    epochs.clear();

    const longLabel = '长期保存（365 天）';
    await open('A', '1');
    expect(find.text(longLabel), findsOneWidget);
    await t.enterText(find.byType(TextField), '我习惯早起');
    await t.pumpAndSettle();
    await tap('仅本次使用');
    await tap(longLabel);
    expect(find.textContaining('确认后 365 天'), findsOneWidget);
    const local = FlutterSecureStorage();
    expect(await local.readAll(), isEmpty);
    expect(epochs, isEmpty);
    await tap('确认保存在本机');
    final end = now.add(const Duration(days: 365));
    final data = jsonDecode((await local.readAll()).values.single);
    expect(data['source'], '本人本次输入（助手建议）');
    expect(data['until'], end.toIso8601String());
    now = end.subtract(const Duration(seconds: 1));
    await open('A', '1');
    expect(find.textContaining('已记住：我习惯早起'), findsOneWidget);
    expect(find.textContaining('来源：本人本次输入（助手建议）'), findsOneWidget);
    expect(find.textContaining('即将到期（24 小时内）'), findsOneWidget);
    now = end;
    await open('A', '1');
    expect(await local.readAll(), isEmpty);
    expect(find.text('生成新建议'), findsNothing);
    now = DateTime.utc(2026);
    await open('A', '1', adult: false);
    expect(find.text(longLabel), findsNothing);
    await open('A', '1');
    await t.enterText(find.byType(TextField), '我喜欢晨跑');
    await t.pumpAndSettle();
    await tap('仅本次使用');
    expect(find.text('拒绝'), findsOneWidget);
    await tap('保存 1 天');
    await tap('取消');
    await tap('代记');
    expect(find.textContaining('晨跑'), findsNothing);
    expect(find.text('长期保存（365 天）'), findsNothing);
    expect(await const FlutterSecureStorage().readAll(), isEmpty);
    await open('A', '1');
    await t.enterText(find.byType(TextField), '周日下午');
    await t.pumpAndSettle();
    await tap('仅本次使用');
    expect(await const FlutterSecureStorage().readAll(), isEmpty);
    await open('A', '1');
    await tap('代记');
    expect(find.text('保存 7 天'), findsNothing);
    await tap('本人');
    await t.enterText(find.byType(TextField), '周日下午');
    await t.pumpAndSettle();
    await tap('保存 7 天');
    expect(await const FlutterSecureStorage().readAll(), isEmpty);
    await tap('确认保存在本机');
    for (final pair in [('B', '1'), ('A', '2'), ('A', 'personal')]) {
      await open(pair.$1, pair.$2);
      expect(find.textContaining('周日下午'), findsNothing);
    }
    await open('A', '1', adult: false);
    expect(find.textContaining('周日下午'), findsNothing);
    expect(find.text('保存 7 天'), findsNothing);
    await open('A', '1');
    expect(find.textContaining('周日下午'), findsOneWidget);
    const store = FlutterSecureStorage();
    await store.write(key: 'fixture.schedule', value: '已定周日下午');
    await store.write(key: 'fixture.record', value: '原文周日下午');
    final before = Map.of(await store.readAll());
    now = now.add(const Duration(days: 1));
    await t.enterText(find.byType(TextField), '周日上午');
    await t.pumpAndSettle();
    await tap('更正偏好');
    await tap('取消');
    expect(await const FlutterSecureStorage().readAll(), before);
    await t.enterText(find.byType(TextField), '周日上午');
    await t.pumpAndSettle();
    await tap('更正偏好');
    await tap('确认更正');
    await open('A', '1');
    await tap('生成新建议');
    expect(find.text('建议安排：周日上午'), findsOneWidget);
    expect(find.textContaining('周日下午'), findsNothing);
    final corrected = Map.of(await store.readAll());
    final key = before.keys.singleWhere(
      (k) => k.startsWith('yangyang.development.preference.'),
    );
    final expected = jsonDecode(before[key]!) as Map<String, dynamic>;
    expected['content'] = '周日上午';
    expected['source'] = '本人更正';
    expect(corrected, {...before, key: jsonEncode(expected)});
    expect(corrected['fixture.schedule'], '已定周日下午');
    expect(corrected['fixture.record'], '原文周日下午');
    expect(corrected.keys, unorderedEquals(before.keys));
    expect(find.textContaining('来源：本人更正'), findsOneWidget);
    Future<void> edit() async {
      await t.enterText(find.byType(TextField), '周一');
      await t.pumpAndSettle();
      await tap('更正偏好');
    }

    await edit();
    eligible = false;
    await tap('确认更正');
    expect(await store.readAll(), corrected);
    expect(find.textContaining('周日上午'), findsNothing);
    eligible = true;
    await open('A', '1');
    await edit();
    FlutterSecureStorage.setMockInitialValues(Map.of(before));
    await tap('确认更正');
    expect(await store.readAll(), before);
    FlutterSecureStorage.setMockInitialValues(Map.of(corrected));
    await open('A', '1');
    await tap('生成新建议');
    await tap('停止建议');
    expect(find.textContaining('建议安排'), findsNothing);
    expect(await store.readAll(), corrected);
    await tap('生成新建议');
    await tap('忘记偏好');
    await tap('取消');
    expect(await store.readAll(), corrected);
    await tap('忘记偏好');
    await tap('确认忘记');
    expect(find.textContaining('周日上午'), findsNothing);
    expect(await store.read(key: key), isNull);
    await store.write(key: key, value: before[key]);
    await open('A', '1');
    expect(await store.read(key: key), isNull);
    expect(await store.read(key: 'fixture.record'), '原文周日下午');
    Future<Map<String, String>> saveAgain() async {
      await t.enterText(find.byType(TextField), '周日上午');
      await t.pumpAndSettle();
      await tap('保存 7 天');
      await tap('确认保存在本机');
      return Map.of(await store.readAll());
    }

    final second = await saveAgain();
    await tap('忘记偏好');
    await tap('确认忘记');
    final legacy = jsonDecode(before[key]!) as Map<String, dynamic>
      ..remove('epoch');
    for (final old in [
      before,
      corrected,
      second,
      {...before, key: jsonEncode(legacy)},
    ]) {
      FlutterSecureStorage.setMockInitialValues(Map.of(old));
      await open('A', '1');
      expect(await store.read(key: key), isNull);
      expect(find.text('生成新建议'), findsNothing);
      expect(find.textContaining('周日'), findsNothing);
      if (old[key] == jsonEncode(legacy)) {
        expect(find.textContaining('请重新输入并确认保存'), findsOneWidget);
      }
    }
    final third = await saveAgain();
    await tap('生成新建议');
    await edit();
    now = now.add(const Duration(days: 7));
    await tap('确认更正');
    expect(await store.read(key: key), isNull);
    now = DateTime.utc(2026);
    FlutterSecureStorage.setMockInitialValues(Map.of(third));
    await open('A', '1');
    expect(find.textContaining('周日上午'), findsNothing);
    expect(
      (await store.readAll()).keys,
      unorderedEquals(['fixture.record', 'fixture.schedule']),
    );
  });

  testWidgets('确认时权限失效或核验异常不写入，仍可本次使用', (t) async {
    FlutterSecureStorage.setMockInitialValues({});
    for (final offline in [false, true]) {
      var checks = 0;
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PreferenceBox(
              key: UniqueKey(),
              owner: 'A',
              space: 'home',
              label: '小家',
              check: () async {
                if (++checks == 1) return true;
                if (offline) throw StateError('offline');
                return false;
              },
            ),
          ),
        ),
      );
      Future<void> tap(String label) async {
        await t.tap(find.text(label));
        await t.pumpAndSettle();
      }

      await tap('我的偏好');
      await t.enterText(find.byType(TextField), '周末看书');
      await t.pumpAndSettle();
      await tap('保存 1 天');
      for (final part in ['周末看书', '来源：本人输入', '用途：安排建议', '空间：小家', '确认后 1 天']) {
        expect(find.textContaining(part), findsOneWidget);
      }
      await tap('取消');
      expect(checks, 1);
      await tap('保存 1 天');
      await tap('确认保存在本机');
      expect(checks, 2);
      expect(find.text('长期保存（365 天）'), findsNothing);
      expect(find.text('保存 1 天'), findsNothing);
      expect(await const FlutterSecureStorage().readAll(), isEmpty);
      await tap('仅本次使用');
      expect(find.textContaining('本次安排参考'), findsOneWidget);
    }
  });
}

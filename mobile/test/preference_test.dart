import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/preference.dart';

void main() {
  testWidgets('仅本人确认后保存，家庭和账号隔离，代记及儿童不可保存，到期清除', (t) async {
    FlutterSecureStorage.setMockInitialValues({});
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
              check: () async => adult,
              clock: () => now,
            ),
          ),
        ),
      );
      await tap('我的偏好');
    }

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
    now = now.add(const Duration(days: 7));
    await open('A', '1');
    expect(await const FlutterSecureStorage().readAll(), isEmpty);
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
      expect(find.text('保存 1 天'), findsNothing);
      expect(await const FlutterSecureStorage().readAll(), isEmpty);
      await tap('仅本次使用');
      expect(find.textContaining('本次安排参考'), findsOneWidget);
    }
  });
}

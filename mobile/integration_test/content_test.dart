import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:http/http.dart' as http;
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/family/presentation/roster_screen.dart';

Future<void> submitAlbum(WidgetTester t, String label) async {
  final button = find.textContaining('$label（');
  await t.ensureVisible(button);
  await t.pumpAndSettle();
  await t.tap(button);
  await t.pumpAndSettle();
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('单项查看与撤销、合影受限后改选春游并验证分享', (t) async {
    const owner = String.fromEnvironment('A');
    const admin = String.fromEnvironment('B');
    Future<void> waitFor(String label) async {
      for (var i = 0; i < 40; i++) {
        await t.pump(const Duration(milliseconds: 250));
        if (find.text(label).evaluate().isNotEmpty) {
          await t.pumpAndSettle();
          return;
        }
      }
      fail('未找到$label');
    }

    Future<void> open(String token, String label) async {
      FlutterSecureStorage.setMockInitialValues({
        IdentityRepository.sessionKey: token,
      });
      await t.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          child: const MaterialApp(home: RosterScreen()),
        ),
      );
      await waitFor(label);
    }

    Future<void> press(String label) async {
      final button = find.text(label).first;
      await t.ensureVisible(button);
      await t.pumpAndSettle();
      await t.tap(button);
      await t.pumpAndSettle();
    }

    Future<void> showAs(String token, String label) async {
      await open(token, '内容权限');
      await press('内容权限');
      await waitFor(label);
    }

    await showAs(owner, '允许查看');
    await press('允许查看');
    await waitFor('撤销查看');
    await showAs(admin, '使用查看');
    for (final label in ['下载', '导出', '转交', '分享', '互动', '代记', '编辑']) {
      expect(find.text('使用$label'), findsNothing);
    }
    await press('使用查看');
    await waitFor('预览 · 春游');
    await showAs(owner, '撤销查看');
    await press('撤销查看');
    await waitFor('已撤销');
    await showAs(admin, '允许查看');
    expect(find.text('使用查看'), findsNothing);
    await showAs(owner, '允许查看');
    await t.tap(find.textContaining('批量核对').first);
    await t.pumpAndSettle();
    await press('家庭全选');
    int count() => t
        .widgetList<CheckboxListTile>(find.byType(CheckboxListTile))
        .where((i) => i.value == true)
        .length;
    final total = count();
    expect(total, greaterThan(0));
    await press('出游相册');
    expect(count() * 3, total * 2);
    await submitAlbum(t, '允许查看');
    await waitFor('已授权');
    await showAs(admin, '使用查看');
    expect(find.text('使用查看'), findsNWidgets(2));
    expect(find.text('甲乙合影'), findsOneWidget);
    expect(find.text('居家阅读'), findsNothing);
    await showAs(owner, '撤销查看');
    await t.tap(find.textContaining('批量核对').first);
    await t.pumpAndSettle();
    await press('出游相册');
    await submitAlbum(t, '撤销查看');
    await waitFor('已撤销');
    await press('单条 · 合影');
    await t.ensureVisible(find.textContaining('成员 · ').first);
    await t.pumpAndSettle();
    await t.tap(find.textContaining('成员 · ').first);
    await t.pumpAndSettle();
    await press('分享');
    expect(find.textContaining('缺甲、乙'), findsWidgets);
    expect(
      t
          .widget<FilledButton>(find.widgetWithText(FilledButton, '允许分享（3项）'))
          .onPressed,
      isNull,
    );
    await press('单条 · 春游');
    expect(find.textContaining('允许分享（'), findsOneWidget);
    Future<void> submitSelection(String action) async {
      final button = find.textContaining('$action分享（');
      await t.ensureVisible(button);
      await t.pumpAndSettle();
      await t.tap(button);
      await t.pumpAndSettle();
    }

    await submitSelection('允许');
    await waitFor('已授权');
    await showAs(admin, '使用分享');
    expect(find.text('使用分享'), findsOneWidget);
    expect(find.text('甲乙合影'), findsNothing);
    await press('暂存分享');
    await press('核权并发送（1）');
    await waitFor('已分享摘要到本人模拟收件箱');
    await press('暂存分享');
    final client = http.Client();
    final api = ApiClient(Transport(client));
    final item = (await api.contentList(admin)).items
        .firstWhere((r) => !r.outgoing);
    Future<void> change(String mode) async {
      await api.contentAction(
        ContentAction(
          familyId: item.familyId,
          creator: item.creator,
          recipient: item.recipient,
          key: 'share',
          mode: mode,
        ),
        owner,
      );
    }

    await change('deny');
    await press('核权并发送（1）');
    await waitFor('没有仍有效的待发任务');
    expect(find.text('使用分享'), findsNothing);
    expect(find.text('已分享摘要到本人模拟收件箱'), findsNothing);
    expect(find.text('核权并发送（1）'), findsNothing);
    await change('allow');
    client.close();
    await showAs(owner, '撤销分享');
    await t.tap(find.textContaining('批量核对').first);
    await t.pumpAndSettle();
    await press('单条 · 春游');
    await press('分享');
    await submitSelection('撤销');
    await waitFor('已撤销');
  });
}

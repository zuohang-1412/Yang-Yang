import 'dart:async';

import 'package:flutter/services.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/yangyang_app.dart';

void main() {
  const key = 'yangyang.device.display.v1';
  const app = ProviderScope(child: YangYangApp());
  testWidgets('首次读取失败和已锁冷启动都不可见', (t) async {
    for (final value in ['invalid', '1']) {
      FlutterSecureStorage.setMockInitialValues({key: value});
      await t.pumpWidget(app);
      await t.pumpAndSettle();
      expect(find.text('内容已遮挡'), findsOneWidget);
      expect(find.text('私人日记'), findsNothing);
      await t.pumpWidget(const SizedBox());
    }
  });
  testWidgets('三个显示选项独立保存，遮挡阻止返回下层', (t) async {
    FlutterSecureStorage.setMockInitialValues({});
    await t.pumpWidget(app);
    await t.pumpAndSettle();
    Future<void> tap(Finder f) async {
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await tap(find.bySemanticsLabel('应用锁与长辈模式'));
    for (final name in ['增大字号', '高对比度', '简明首页']) {
      await tap(find.text(name));
    }
    await tap(find.text('完成'));
    expect(await const FlutterSecureStorage().read(key: key), '14');
    expect(find.text('试用示例家庭'), findsNothing);
    await tap(find.bySemanticsLabel('一键遮挡'));
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('手机号登录'), findsNothing);
    await tap(find.text('解除遮挡'));
    expect(find.text('手机号登录'), findsOneWidget);
  });

  testWidgets('验证失败、换号与后台迟到回调不得恢复弹窗或旧会话', (t) async {
    FlutterSecureStorage.setMockInitialValues({key: '1'});
    var result = Completer<bool>();
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/local_auth'),
      (call) => result.future,
    );
    await t.pumpWidget(app);
    await t.pumpAndSettle();
    Future<void> verify() async {
      await t.tap(find.text('验证并查看'));
      await t.pumpAndSettle();
    }

    for (final event in ['失败', '换号', '后台', '通过']) {
      result = Completer<bool>();
      await verify();
      if (event == '换号') IdentityRepository.sessionRevision.value++;
      if (event == '后台') {
        for (final state in [
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]) {
          t.binding.handleAppLifecycleStateChanged(state);
        }
      }
      result.complete(event != '失败');
      await t.pumpAndSettle();
      expect(find.text('手机号登录'), event == '通过' ? findsOneWidget : findsNothing);
    }
    unawaited(
      showDialog<void>(
        context: t.element(find.text('手机号登录')),
        builder: (_) => const AlertDialog(content: Text('虚构私密内容')),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('虚构私密内容'), findsOneWidget);
    await t.tap(find.bySemanticsLabel('一键遮挡'));
    await t.pumpAndSettle();
    expect(find.text('虚构私密内容'), findsNothing);
    expect(find.bySemanticsLabel('虚构私密内容'), findsNothing);
    IdentityRepository.sessionRevision.value++;
    await t.pumpAndSettle();
    await verify();
    expect(find.text('虚构私密内容'), findsNothing);
  });
}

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
  testWidgets('未开启应用锁也在会话切换时清除解码图片', (t) async {
    FlutterSecureStorage.setMockInitialValues({});
    await t.pumpWidget(app);
    await t.pumpAndSettle();
    final provider = MemoryImage(
      (await rootBundle.load('assets/bud.png')).buffer.asUint8List(),
    );
    await t.runAsync(
      () => precacheImage(provider, t.element(find.byType(MaterialApp))),
    );
    await t.pump();
    expect(imageCache.containsKey(provider), isTrue);
    IdentityRepository.sessionRevision.value++;
    expect(imageCache.containsKey(provider), isFalse);
    expect(imageCache.statusForKey(provider).live, isFalse);
  });
  testWidgets('首次读取失败和已锁冷启动都不可见', (t) async {
    for (final value in ['invalid', '-1', '16', '1']) {
      FlutterSecureStorage.setMockInitialValues({key: value});
      await t.pumpWidget(app);
      await t.pumpAndSettle();
      expect(find.text(value == '1' ? '秧秧已锁定' : '暂时无法读取隐私设置'), findsOneWidget);
      expect(find.text('解除遮挡'), findsNothing);
      expect(find.text('私人日记'), findsNothing);
      await t.pumpWidget(const SizedBox());
    }
  });
  testWidgets('登录和注册铺满屏幕，底部安全区内没有全局按钮', (t) async {
    t.view.devicePixelRatio = 3;
    t.view.physicalSize = const Size(1320, 2868);
    t.view.padding = const FakeViewPadding(bottom: 102);
    t.view.viewPadding = const FakeViewPadding(bottom: 102);
    addTearDown(t.view.reset);
    FlutterSecureStorage.setMockInitialValues({});
    await t.pumpWidget(app);
    await t.pumpAndSettle();
    for (final next in ['注册新账号', '返回登录']) {
      final page = find.ancestor(
        of: find.text(next),
        matching: find.byType(Scaffold),
      );
      expect(t.getRect(page), const Rect.fromLTWH(0, 0, 440, 956));
      expect(find.bySemanticsLabel('一键遮挡'), findsNothing);
      expect(find.bySemanticsLabel('应用锁与长辈模式'), findsNothing);
      expect(find.byIcon(Icons.settings), findsNothing);
      expect(find.text('隐私与显示'), findsNothing);
      expect(find.text('应用锁'), findsNothing);
      await t.ensureVisible(find.text(next));
      await t.pumpAndSettle();
      await t.tap(find.text(next));
      await t.pumpAndSettle();
    }
    expect(find.text('手机号登录'), findsOneWidget);
  });

  testWidgets('旧版全部开关开启时仍需验证，解锁后仅用系统字号和对比度', (t) async {
    FlutterSecureStorage.setMockInitialValues({key: '15'});
    t.platformDispatcher.textScaleFactorTestValue = 1;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/local_auth'),
      (call) async => true,
    );
    await t.pumpWidget(app);
    await t.pumpAndSettle();
    expect(find.text('秧秧已锁定'), findsOneWidget);
    expect(find.text('手机号登录'), findsNothing);
    await t.tap(find.text('验证并查看'));
    await t.pumpAndSettle();
    final form = t.element(find.text('手机号登录'));
    expect(MediaQuery.textScalerOf(form).scale(10), 10);
    expect(MediaQuery.highContrastOf(form), isFalse);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(find.text('秧秧已锁定'), findsOneWidget);
  });

  testWidgets('系统调整字号和高对比度时登录页同步更新', (t) async {
    FlutterSecureStorage.setMockInitialValues({});
    final platform = t.platformDispatcher;
    addTearDown(platform.clearTextScaleFactorTestValue);
    addTearDown(platform.clearAccessibilityFeaturesTestValue);
    platform.textScaleFactorTestValue = 1.7;
    platform.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
      highContrast: true,
    );
    await t.pumpWidget(app);
    await t.pumpAndSettle();
    BuildContext form() => t.element(find.text('手机号登录'));
    expect(MediaQuery.textScalerOf(form()).scale(10), 17);
    expect(MediaQuery.highContrastOf(form()), isTrue);
    final border = Theme.of(form())
        .inputDecorationTheme
        .enabledBorder!
        .borderSide;
    platform.textScaleFactorTestValue = 1;
    platform.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures();
    await t.pumpAndSettle();
    expect(MediaQuery.textScalerOf(form()).scale(10), 10);
    expect(MediaQuery.highContrastOf(form()), isFalse);
    final normal = Theme.of(form())
        .inputDecorationTheme
        .enabledBorder!
        .borderSide;
    expect(border.width, greaterThan(normal.width));
    expect(
      border.color.computeLuminance(),
      lessThan(normal.color.computeLuminance()),
    );
    expect(t.takeException(), isNull);
  });

  testWidgets('未开应用锁时离开自动保护内容，回来直接恢复原页面', (t) async {
    FlutterSecureStorage.setMockInitialValues({});
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpWidget(app);
    await t.pumpAndSettle();
    await t.ensureVisible(find.text('注册新账号'));
    await t.pumpAndSettle();
    await t.tap(find.text('注册新账号'));
    await t.pumpAndSettle();
    expect(find.text('注册并登录'), findsOneWidget);
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      t.binding.handleAppLifecycleStateChanged(state);
      await t.pump();
      expect(find.text('注册并登录'), findsNothing);
      expect(find.bySemanticsLabel('注册并登录'), findsNothing);
    }
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(find.text('注册并登录'), findsOneWidget);
    expect(find.text('验证并查看'), findsNothing);
    expect(find.text('解除遮挡'), findsNothing);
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
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await t.pumpAndSettle();
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('秧秧已锁定'), findsOneWidget);
    expect(find.text('虚构私密内容'), findsNothing);
    expect(find.bySemanticsLabel('虚构私密内容'), findsNothing);
    IdentityRepository.sessionRevision.value++;
    await t.pumpAndSettle();
    await verify();
    expect(find.text('虚构私密内容'), findsNothing);
  });
}

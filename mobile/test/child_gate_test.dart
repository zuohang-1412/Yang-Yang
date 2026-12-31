import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/child_mode.dart';

void main() {
  testWidgets('冷启休息页、返回、深链、后台、取消和核验不可用仍隔离，成功才退出', (t) async {
    FlutterSecureStorage.setMockInitialValues({
      'yangyang.device.child.v1': '["fiction","slot",3,[],0]',
    });
    int result = 0;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/local_auth'),
      (call) async {
        if (result == 1) throw PlatformException(code: 'unavailable');
        return result == 2;
      },
    );
    await t.pumpWidget(
      const ProviderScope(
        child: ChildGate(child: MaterialApp(home: Text('成人入口'))),
      ),
    );
    await t.pumpAndSettle();
    expect(find.textContaining('该休息'), findsOneWidget);
    await t.binding.handlePopRoute();
    await t.binding.defaultBinaryMessenger.handlePlatformMessage(
      'flutter/navigation',
      const JSONMethodCodec().encodeMethodCall(
        const MethodCall('pushRouteInformation', {'location': '/children'}),
      ),
      (_) {},
    );
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    for (result = 0; result < 3; result++) {
      expect(find.text('成人入口', skipOffstage: false), findsNothing);
      await t.tap(find.text('家长验证退出'));
      await t.pumpAndSettle();
    }
    expect(find.text('成人入口'), findsOneWidget);
  });
}

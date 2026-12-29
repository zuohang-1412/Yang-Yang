import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

// Expiring grants and shift handovers remain separate from daily elder care.
Future<void> openGrantRoute(WidgetTester tester, {String? family}) async {
  final context = tester.element(find.byTooltip('刷新邀请'));
  GoRouter.of(context).push(
    Uri(
      path: '/care',
      queryParameters: family == null ? null : {'family': family},
    ).toString(),
  );
  await tester.pumpAndSettle();
}

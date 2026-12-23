import 'features/reminders.dart'
    show DailyRunner, dailyChannel, startDailyChecks;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app/yangyang_app.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  startDailyChecks();
  runApp(const ProviderScope(child: YangYangApp()));
}

@pragma('vm:entry-point')
Future<void> dailyMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  final done = await DailyRunner.check();
  await dailyChannel.invokeMethod<void>('finish', done);
}

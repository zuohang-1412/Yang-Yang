import 'features/experience_recovery.dart';
import 'features/scene_store.dart';
import 'features/child_mode.dart';

import 'dart:async';

import 'features/playlist.dart' show playlistRecovery;
import 'features/short_clips.dart' show clipRecovery;

import 'features/medication_alert.dart';
import 'features/cycle_privacy.dart' show cycleRecovery;
import 'features/reminders.dart'
    show DailyRunner, dailyChannel, startDailyChecks;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app/yangyang_app.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  unawaited(sceneRoot.then<void>((_) {}));
  unawaited(playlistRecovery);
  unawaited(clipRecovery);
  unawaited(experienceRecovery);
  unawaited(cycleRecovery.then<void>((_) {}));
  unawaited(MedicationAlert.clear());
  startDailyChecks();
  runApp(const ProviderScope(child: ChildGate(child: YangYangApp())));
}

@pragma('vm:entry-point')
Future<void> dailyMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  final done = await DailyRunner.check();
  await dailyChannel.invokeMethod<void>('finish', done);
}

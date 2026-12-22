// Debug-only simulator fixture. Launch seven times without reinstalling.
// Android runs with notification permission granted on the disposable AVD.
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/birthday_rule.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/features/reminders.dart';

class _Offline extends IdentityRepository {
  _Offline() : super(ApiClient(Transport()), vault);
  @override
  Future<String?> diaryOwner() async => 'fiction913';
  @override
  Future<T> authenticated<T>(
    Future<T> Function(ApiClient, String) call,
  ) async => throw StateError('offline');
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  const owner = 'fiction913', key = 'reminders.v1.$owner';
  final stage = int.parse(await vault.read(key: 'probe913') ?? '0');
  Future<bool> verify() async => true;
  final now = DateTime.now();
  if (stage == 0 || stage == 3) {
    final days = stage + 1;
    await checkBirthday(
      owner,
      verify,
      confirm: (
        md: dayCode(DateTime(now.year, now.month, now.day + days)).substring(4),
        days: days,
        hour: 0,
        end: dayCode(now),
      ),
      automatic: true,
    );
  }
  if (stage == 1) await automationStatus(owner, verify, action: '暂停');
  if (stage == 2) {
    await automationStatus(owner, verify, action: '恢复');
    await automationStatus(owner, verify, action: '删除');
  }
  final data = jsonDecode(await vault.read(key: key) ?? '{"seen":[]}');
  final quiet = [0, 1, 3, 4].contains(stage);
  data['rules'] = [
    ReminderRule(),
    ReminderRule()
      ..enabled = true
      ..start = 0
      ..end = quiet ? 1440 : 0,
    ReminderRule(),
  ];
  await vault.write(key: key, value: jsonEncode(data));
  runApp(MaterialApp(home: Scaffold(body: ReminderBell(owner, _Offline()))));
  await Future<void>.delayed(const Duration(seconds: 5));
  final seen = jsonDecode((await vault.read(key: key))!)['seen'].length;
  final blocked = (await stoppedTasks(owner)).length;
  final count = (await todoRows(owner)).length;
  if (seen != (stage >= 5 ? 1 : 0) ||
      blocked != (stage >= 1 ? 1 : 0) ||
      count != (stage >= 3 ? 2 : 1)) {
    throw StateError('probe $stage $seen $blocked $count');
  }
  await vault.write(key: 'probe913', value: '${stage + 1}');
  debugPrint('PROBE913 $stage seen=$seen stopped=$blocked todos=$count');
}

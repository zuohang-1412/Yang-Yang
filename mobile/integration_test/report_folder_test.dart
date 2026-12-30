import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:yangyang/features/diary_store.dart' show clipChannel;
import 'package:yangyang/features/ledger.dart';

// Manual simulator check. Cancel once, then choose a disposable local folder.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('本地目录取消后重新选择，原生写入并回读 CSV', (tester) async {
    final ledger = Ledger()
      ..post(
        Posting('demo', '本', '甲', '支出', 100, 20251231, [
          '=1',
          '旅行',
          '商,"店',
          '',
          '交通',
        ], ''),
      );
    final csv = ledger.report('本', '甲', 20251231, 20251231).csv;
    Future<bool?> pick() => clipChannel.invokeMethod<bool>('pickStories');
    expect(await pick(), false);
    expect(await pick(), true);
    var keep = false;
    try {
      await clipChannel.invokeMethod<void>('writeStory', {
        'name': 'Copy.csv',
        'bytes': utf8.encode(csv),
        'append': false,
      });
      keep = true;
    } finally {
      await clipChannel.invokeMethod<void>('finishStories', keep);
    }
  }, skip: !const bool.fromEnvironment('LOCAL_REPORT_PICKER'));
}

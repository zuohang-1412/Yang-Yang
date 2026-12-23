import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/backup_button.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/backup_copy.dart';

void main() {
  for (final scope in ['个人', 'family']) {
    testWidgets('$scope 超限先提示，不读原件、不询问密钥、不上传', (t) async {
      final limit = scope == '个人' ? 320 * (262144 - 28) : 8 * 262144;
      var sent = 0;
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BackupButton(
              scope: scope,
              owner: 'a',
              personal: scope == '个人',
              send: (req) async {
                sent++;
                throw StateError('unexpected');
              },
              snapshot: () async => throw ArchiveTooLarge(scope, limit + 1),
            ),
          ),
        ),
      );
      await t.tap(find.text('创建秧秧备份'));
      await t.pumpAndSettle();
      expect(
        find.textContaining('${scope == "个人" ? "个人" : "家庭"}副本超限'),
        findsOneWidget,
      );
      expect(find.textContaining('$limit 字节'), findsOneWidget);
      expect(find.byKey(const ValueKey('recovery-code')), findsNothing);
      expect(find.textContaining('损坏'), findsNothing);
      expect(sent, 0);
    });
    test('$scope 精确边界及超出一字节', () {
      final limit = scope == '个人' ? 320 * (262144 - 28) : 8 * 262144;
      expect(archiveParts(scope, limit), scope == '个人' ? 320 : 8);
      expect(
        () => archiveParts(scope, limit + 1),
        throwsA(isA<ArchiveTooLarge>()),
      );
    });
  }
  test('两件各 50 MiB 在打开原件前拒绝', () {
    var opened = false;
    expect(
      () => BackupPlan(
        'a',
        '个人',
        [
          for (int i = 0; i < 2; i++)
            {'video': 'hash', 'videoBytes': 52428800, 'id': '$i', 'body': '虚构'},
        ],
        (row, emit) async {
          opened = true;
        },
      ),
      throwsA(isA<ArchiveTooLarge>()),
    );
    expect(opened, isFalse);
  });
  test('实际 UTF-8 和 Base64 长度包含转义与填充', () async {
    for (final n in [12, 13, 14]) {
      final item = {
        'id': '1',
        'body': '虚构"\n',
        'videoBytes': n,
        'video': 'hash',
      };
      final clip = base64Encode(List.filled(n, 1));
      final plan = BackupPlan('a', '个人', [
        item,
      ], (row, emit) => emit(ascii.encode(clip)));
      final out = <int>[];
      await plan.write((bytes) async => out.addAll(bytes));
      expect(out.length, plan.length);
      expect(jsonDecode(utf8.decode(out))['items'].single['clip'], clip);
    }
  });
}

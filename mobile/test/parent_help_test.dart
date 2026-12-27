import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/diary.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Scope extends Fake implements IdentityRepository {
  bool offline = false;
  int reads = 0;
  List<HealthMoment> moments = const [];
  Completer<WorkBoard>? delay;
  static const board = WorkBoard(
    assistance: [
      Assistance(
        home: '小家',
        nickname: '小禾',
        publicId: 'YY123',
        role: 'primary',
        schoolAge: true,
      ),
    ],
    readers: [],
    received: [],
    sent: [],
  );
  @override
  Future<T> authenticatedOwner<T>(
    String owner,
    Future<T> Function(ApiClient, String) operation,
  ) async {
    expect(owner, 'YY456');
    if (offline) throw const ApiFailure('network');
    if (T == WorkBoard) {
      reads++;
      return (await (delay?.future ?? Future.value(board))) as T;
    }
    return HealthHistory(items: moments, until: '', localTarget: 'self') as T;
  }
}

void main() {
  testWidgets('我的档案优先显示换牙发生日，缺少记录时间仍保留署名', (t) async {
    final dir = createLocalRecordFixture();
    addTearDown(() => dir.deleteSync(recursive: true));
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (call) async => dir.path,
    );
    FlutterSecureStorage.setMockInitialValues({});
    await t.binding.setSurfaceSize(const Size(500, 1600));
    addTearDown(() => t.binding.setSurfaceSize(null));
    HealthMoment fact(String value, String occurred, String recorded) =>
        HealthMoment(
          category: '成长',
          value: value,
          author: '记录人 abc1234567',
          occurred: occurred,
          recorded: recorded,
          appointment: false,
        );
    final repo = _Scope()
      ..moments = [
        fact('乳牙脱落 UL2 · 牙图第 3 版', '2025-02-01', ''),
        fact('恒牙萌出 UL2 · 牙图第 3 版', '2025-03-01', ''),
        fact('身高', '2025-04-01T10:00+08:00', '2025-04-02T01:00Z'),
        fact('体重', '', '2025-05-10T01:00Z'),
        fact('旧记录', '', ''),
      ];
    await t.pumpWidget(MaterialApp(home: myProfile(repo, 'YY456')));
    await t.pumpAndSettle();
    for (final day in [
      '2025-02-01',
      '2025-03-01',
      '2025-04-01',
      '2025-05-10',
      '日期未记录',
    ]) {
      expect(find.text('记录人 abc1234567 · $day'), findsOneWidget);
    }
    expect(find.textContaining('恒牙萌出 UL2'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('协助名单定时核权保留收起状态，离线隐藏，换号丢弃迟到名单', (t) async {
    final dir = createLocalRecordFixture();
    addTearDown(() => dir.deleteSync(recursive: true));
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (call) async => dir.path,
    );
    FlutterSecureStorage.setMockInitialValues({});
    final repo = _Scope();
    await t.pumpWidget(MaterialApp(home: myProfile(repo, 'YY456')));
    await t.pumpAndSettle();
    expect(find.textContaining('主要代管'), findsOneWidget);
    await t.tap(find.text('家长协助范围'));
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 10));
    await t.pumpAndSettle();
    expect(repo.reads, 2);
    expect(find.textContaining('主要代管'), findsNothing);
    await t.tap(find.text('家长协助范围'));
    await t.pumpAndSettle();
    expect(find.textContaining('主要代管'), findsOneWidget);
    repo.offline = true;
    await t.pump(const Duration(seconds: 10));
    await t.pumpAndSettle();
    expect(find.textContaining('主要代管'), findsNothing);
    expect(find.text('家长协助范围'), findsNothing);
    repo.offline = false;
    repo.delay = Completer();
    await t.tap(find.byIcon(Icons.refresh));
    await t.pump();
    IdentityRepository.sessionRevision.value++;
    repo.delay!.complete(_Scope.board);
    await t.pumpAndSettle();
    expect(find.text('家长协助范围'), findsNothing);
  });
}

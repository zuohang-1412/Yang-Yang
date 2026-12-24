import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/features/receipt.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('只取唯一明确的实付，多个候选与精度不明均手填', () {
    const ticket =
        '商户：月亮店\n订单号 888888888\n原价 999.00\n优惠 959.93\n实付金额：￥39.07元\n找零 60.93';
    expect(receiptFields(ticket), (merchant: '月亮店', amount: '39.07'));
    for (final info in [
      '商户号：12345',
      '商户编号 A123',
      '商户电话：123',
      '商户地址云路',
      '商户名称：',
      '商户：',
      'MERCHANT ID: ABC',
      '商户代码AB',
    ]) {
      expect(receiptFields(info).merchant, isEmpty);
      expect(receiptFields('$info\n$ticket').merchant, '月亮店');
    }
    for (final line in ['实付：12.30', '实付：39.07', 'PAID: ?']) {
      expect(receiptFields('$ticket\n$line').amount, isEmpty);
    }
    for (final line in [
      '总计 99.00',
      '实付 1.003',
      '实付 -5',
      '实付 0',
      '实付 1,000',
      '实付 9 9',
    ]) {
      expect(receiptFields(line).amount, isEmpty);
    }
    expect(receiptFields('实际支付 0.01').amount, '0.01');
  });
  const owner = 'YY0000000003';
  late IdentityRepository repo;
  Future<void> login(String id) => repo.saveSession(
    SignIn(
      token: id,
      profile: Profile(yangyangId: id, nickname: '虚构'),
      created: false,
    ),
  );
  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    repo = IdentityRepository(
      ApiClient(Transport()),
      const FlutterSecureStorage(),
    );
    await login(owner);
  });
  test('并发同号去重，拒绝改写和换号读，重登可查可删除', () async {
    final rev = IdentityRepository.sessionRevision.value,
        scope = IdentityRepository.receiptScope.value;
    Future<List<Map<String, dynamic>>> add(int cents) => repo.receipts(
      owner,
      rev,
      scope,
      operation: 'a',
      merchant: '虚构',
      cents: cents,
    );
    await Future.wait([add(107), add(107)]);
    await expectLater(add(108), throwsStateError);
    expect(await repo.receipts(owner, rev, scope), hasLength(1));
    const other = 'YY0000000004';
    await login(other);
    await expectLater(add(107), throwsA(isA<ApiFailure>()));
    expect(
      await repo.receipts(
        other,
        IdentityRepository.sessionRevision.value,
        scope,
      ),
      isEmpty,
    );
    await login(owner);
    final now = IdentityRepository.sessionRevision.value;
    expect((await repo.receipts(owner, now, scope)).single['cents'], 107);
    expect(await repo.receipts(owner, now, scope, remove: 'a'), isEmpty);
  });
  for (final action in ['恢复', '取消', '切家', '换号', '识别中取消']) {
    testWidgets('$action 后核对图片与识别结果', (t) async {
      final pending = Completer<Uint8List?>();
      const channel = MethodChannel('yangyang/reminders');
      final ocr = Completer<String>();
      final messenger = t.binding.defaultBinaryMessenger;
      var calls = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'receiptOCR');
        calls++;
        return ocr.future;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      ReceiptEntry.testPhoto = () => pending.future;
      addTearDown(() => ReceiptEntry.testPhoto = null);
      await t.pumpWidget(
        MaterialApp(home: Scaffold(body: ReceiptEntry(owner, repo))),
      );
      await t.tap(find.text('记一笔 · 本机票据'));
      await t.pumpAndSettle();
      await t.tap(find.text('选票据照片识别'));
      await t.pump();
      for (final stage in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
      ]) {
        t.binding.handleAppLifecycleStateChanged(stage);
      }
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      if (action == '取消') await t.tap(find.text('取消草稿'));
      if (action == '切家') IdentityRepository.receiptScope.value++;
      if (action == '换号') await login('YY0000000004');
      pending.complete(Uint8List(1));
      await t.pumpAndSettle();
      if (action == '识别中取消') {
        await t.tap(find.text('取消草稿'));
        await t.pump();
      }
      ocr.complete('商户：虚构店\n实付：1.07');
      await t.pumpAndSettle();
      expect(calls, ['恢复', '识别中取消'].contains(action) ? 1 : 0);
      expect(find.text('虚构店'), action == '恢复' ? findsOneWidget : findsNothing);
      expect(find.textContaining('识别失败'), findsNothing);
      expect(
        find.textContaining('范围已变化'),
        ['切家', '换号'].contains(action) ? findsOneWidget : findsNothing,
      );
    });
  }
}

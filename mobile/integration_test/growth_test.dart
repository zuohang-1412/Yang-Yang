import 'package:yangyang/features/identity/data/identity_repository.dart';
import "package:material_ui/material_ui.dart" show Card;

import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../test/family_support.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('同一档案分别代记', (t) async {
    const token = String.fromEnvironment('YY_DEMO');
    expect(token.isNotEmpty, isTrue);
    FlutterSecureStorage.setMockInitialValues({
      IdentityRepository.sessionKey: token,
    });
    await t.pumpWidget(const ProviderScope(child: YangYangApp()));
    await t.pumpAndSettle();
    for (final label in ['孩子的档案', '本家成长代记']) {
      await tapText(t, label);
      await t.pump(const Duration(seconds: 1));
      await t.pumpAndSettle();
    }
    final shared = find.textContaining('跨家统一代管');
    await t.ensureVisible(shared);
    final label = Platform.isIOS ? '散步' : '共读';
    final button = find.descendant(
      of: find.ancestor(of: shared, matching: find.byType(Card)),
      matching: find.text(Platform.isIOS ? label : '快速记共读'),
    );
    await t.ensureVisible(button);
    await t.pumpAndSettle();
    await t.tap(button);
    await t.pumpAndSettle();
    await tapText(t, '确认记录');
    await t.pump(const Duration(seconds: 1));
    await t.pumpAndSettle();
    expect(find.text('已记录'), findsOneWidget);
    expect(find.textContaining('  $label'), findsOneWidget);
    expect(find.textContaining(Platform.isIOS ? '  共读' : '  散步'), findsNothing);
  });
}

import 'package:yangyang/api/client.g.dart';

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/features/todo.dart';

class OfflineRepo extends Fake implements IdentityRepository {}

void main() {
  testWidgets('本人记录与代班分离，重复、过期或撤权时回滚', (t) async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (call) async => dir.path,
    );
    FlutterSecureStorage.setMockInitialValues({});

    Future<bool> ok() async => true;
    const note = (kind: '随访', at: 123456, feeling: '虚构心情', epoch: '初次');
    await recoveryNotes('禾', ok, add: note);
    final off = (await recoveryNotes(
      '禾',
      ok,
      toggle: note,
      nextEpoch: '',
    )).single;
    expect(off.epoch, isEmpty);
    expect(off.feeling, note.feeling);
    await expectLater(
      recoveryNotes('禾', ok, toggle: note, nextEpoch: '旧确认'),
      throwsStateError,
    );
    expect(
      (await recoveryNotes('禾', ok, toggle: off, nextEpoch: '初次')).single,
      note,
    );
    await expectLater(
      recoveryNotes('禾', ok, shift: '代班 · 虚构心情', due: 234567),
      throwsStateError,
    );
    expect(await recoveryNotes('远', ok), isEmpty);
    int checks = 0;
    await expectLater(
      recoveryNotes('禾', () async => ++checks < 2, toggle: note, nextEpoch: ''),
      throwsStateError,
    );
    expect((await recoveryNotes('禾', ok)).single, note);
    await recoveryNotes('禾', ok, shift: shiftTasks.first, due: 234567);
    await expectLater(
      recoveryNotes('禾', ok, shift: shiftTasks.first, due: 234567),
      throwsStateError,
    );
    final row = (await todoRows('禾')).single;
    expect(row.title, shiftTasks.first);
    expect(row.due, 234567);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: Todos(owner: '禾', repo: OfflineRepo(), verify: ok),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    final state = t.state<TodosState>(find.byType(Todos));
    const person = Candidate(ref: 'a', name: '远');
    final pending = state.invite(row, person);
    await t.pumpAndSettle();
    expect(find.text('确认发送代班请求'), findsOneWidget);
    state.didChangeAppLifecycleState(AppLifecycleState.inactive);
    await t.pumpAndSettle();
    await pending;
    expect(find.text('确认发送代班请求'), findsNothing);
    expect((await todoRows('禾')).single.state, isNull);
    await t.pumpWidget(const SizedBox.shrink());
  });
}

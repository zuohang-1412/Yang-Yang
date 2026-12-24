import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/features/personal_tools.dart';

class _Closure extends Transport {
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    expect(path, '/v1/me/closure/decision');
    return {'submitted': true, 'report': 'fixture'};
  }
}

class _Vault implements FlutterSecureStorage {
  final data = {
    IdentityRepository.sessionKey: 'fixture',
    IdentityRepository.bindingKey:
        '${sha256.convert(utf8.encode('fixture'))}:owner',
    'personal.record': 'keep',
  };
  Symbol? failure;
  Completer<void>? delay;
  final pending = Completer<void>();
  @override
  dynamic noSuchMethod(Invocation call) {
    final key = call.namedArguments[#key] as String;
    if (key.endsWith('.entry') && call.memberName == failure) {
      throw StateError('fixture');
    }
    if (call.memberName == #read) {
      final value = data[key];
      if (key.endsWith('.entry') && delay != null) {
        pending.complete();
        return delay!.future.then<String?>((_) => value);
      }
      return Future<String?>.value(value);
    }
    if (call.memberName == #delete) {
      data.remove(key);
    } else if (call.memberName == #write) {
      data[key] = call.namedArguments[#value] as String;
    } else {
      return super.noSuchMethod(call);
    }
    return Future<void>.value();
  }
}

void main() {
  late _Vault vault;
  late IdentityRepository repo;
  late int revision;
  setUp(() {
    vault = _Vault();
    final link = Transport();
    addTearDown(link.close);
    repo = IdentityRepository(ApiClient(link), vault);
    revision = IdentityRepository.sessionRevision.value;
  });
  test('暂停只删除本人入口，损坏值关闭，拒绝其他账号', () async {
    await repo.personalStage('owner', revision, select: PersonalStage.pregnant);
    final key = vault.data.keys.singleWhere((k) => k.endsWith('.entry'));
    await expectLater(
      repo.personalStage('other', revision),
      throwsA(isA<ApiFailure>()),
    );
    vault.data[key] = 'invalid';
    expect(await repo.personalStage('owner', revision), PersonalStage.off);
    await repo.personalStage('owner', revision, select: PersonalStage.off);
    expect(vault.data.containsKey(key), isFalse);
    expect(vault.data['personal.record'], 'keep');
  });
  test('换号使迟到读取和排队的开启失效', () async {
    vault.delay = Completer<void>();
    final read = repo.personalStage('owner', revision);
    await vault.pending.future;
    final write = repo.personalStage(
      'owner',
      revision,
      select: PersonalStage.preparing,
    );
    IdentityRepository.sessionRevision.value++;
    vault.delay!.complete();
    await Future.wait([
      for (final task in [read, write])
        expectLater(task, throwsA(isA<ApiFailure>())),
    ]);
    expect(vault.data.keys.any((k) => k.endsWith('.entry')), isFalse);
  });
  test('确认提交注销清除本人入口，保留其他账号', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final link = _Closure();
    addTearDown(link.close);
    final closing = IdentityRepository(ApiClient(link), vault);
    await closing.personalStage(
      'owner',
      revision,
      select: PersonalStage.pregnant,
    );
    vault.data['other.entry'] = 'preparing';
    await closing.decideClosure(
      const Decision(ticket: 'fixture', confirmed: true),
    );
    expect(vault.data.keys.where((k) => k.endsWith('.entry')), ['other.entry']);
  });
  test('延迟的保存不能覆盖随后提交的暂停', () async {
    vault.delay = Completer<void>();
    final saving = repo.personalStage(
      'owner',
      revision,
      select: PersonalStage.preparing,
    );
    await vault.pending.future;
    final pause = repo.personalStage(
      'owner',
      revision,
      select: PersonalStage.off,
    );
    vault.delay!.complete();
    vault.delay = null;
    await saving;
    expect(await pause, PersonalStage.off);
    expect(await repo.personalStage('owner', revision), PersonalStage.off);
  });
  testWidgets('读写失败不能假报开启或暂停，失活隐藏页面', (t) async {
    vault.failure = #read;
    await t.pumpWidget(
      MaterialApp(home: Scaffold(body: PersonalTools('owner', repo))),
    );
    Future<void> tap(String label) async {
      await t.tap(find.text(label));
      await t.pumpAndSettle();
    }

    await tap('小家 · 个人工具');
    vault.failure = #write;
    await tap('重新读取');
    await tap('选择备孕');
    vault.failure = null;
    await tap('重新读取');
    expect(find.text('入口已关闭'), findsOneWidget);
    await tap('选择孕期');
    vault.failure = #delete;
    await tap('暂停并关闭入口');
    expect(find.text('入口已关闭'), findsNothing);
    await tap('重新读取');
    expect(find.text('当前入口 · 孕期'), findsOneWidget);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(find.textContaining('孕期'), findsNothing);
  });
}

import 'dart:convert';

import 'package:uuid/uuid.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'accounts.dart';

import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/backup_copy.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Offline extends Transport {
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async => throw const ApiFailure('network');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('个人密钥确认和本机读回', (t) async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    c.listen(identityProvider, (_, _) {});
    final repo = c.read(identityProvider);
    final phone =
        '139${DateTime.now().microsecondsSinceEpoch.toString().substring(8)}';
    final owner = (await testAccount(repo, phone, '虚构')).profile.yangyangId;
    final peerApi = ApiClient(Transport());
    addTearDown(peerApi.transport.close);
    final peer = await testSession(peerApi, '138${phone.substring(3)}', '虚构家人');
    final invite = await peerApi.invitePartner(
      PartnerRequest(
        yangyangId: owner,
        requestId: const Uuid().v4(),
        intent: 'new_family',
      ),
      peer.token,
    );
    await repo.authenticated(
      (a, t) => a.acceptPartner(
        InvitationAction(invitationId: invite.invitationId),
        t,
      ),
    );
    Future<LifeScope> enable(ApiClient a, String t) async {
      final scope = (await a.lifeBoard(t)).scopes.single;
      return a.changeLifeScope(
        LifeScope.fromJson({...scope.toJson(), 'enabled': true}),
        t,
      );
    }

    final family = await repo.authenticated(enable);
    await enable(peerApi, peer.token);
    LifeRequest story(String from, String to, String body) => LifeRequest(
      author: from,
      family: family.family,
      rosterVersion: family.revision,
      record: const Uuid().v4(),
      version: 0,
      readers: [LifeReader(publicId: to)],
      content: body,
    );
    await repo.authenticated(
      (a, t) => a.syncLife(story(owner, peer.profile.yangyangId, '虚构家庭文字'), t),
    );
    await peerApi.syncLife(
      story(peer.profile.yangyangId, owner, '排除来件'),
      peer.token,
    );
    const png =
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';
    final sample = {
      'author': owner,
      'kind': '时光日记',
      'subject': '自己',
      'body': '虚构日记',
      'backup': true,
      'time': DateTime.now().toIso8601String(),
    };
    await diaryRows(
      owner,
      appendActive: () => true,
      append: {
        ...sample,
        'photo': png,
        // Legacy original without a stored digest.
        'memory': '排除记忆',
        'apiKey': '排除凭据',
      },
    );
    await diaryRows(
      owner,
      appendActive: () => true,
      append: {...sample, 'draft': true, 'body': '排除草稿'},
    );
    // Synthetic ten-frame H.264 clip followed by a 256 KiB free box.
    final raw = Uint8List.fromList([
      ...base64Decode(
        'AAAAHGZ0eXBtcDQyAAAAAWlzb21tcDQxbXA0MgAAAAFtZGF0AAAAAAAAAaQAAAAeBgUaR1ZK3FxMQz+U78URPNFDqAH/zMz/AgAB5gCAAAAAQCW4IB/eCOVM/4JOabUNuzFeOietABEoZpK99/jJPC3AXC/EC9uzmbV4fTwUJiBkgwAAC8oFf/wChPO/YYCjjKgAAAAkIeEQX/5ADR0f/g/FocVa9/RruEQ6NAsJLTKjd1vcAEhQLf2cAAAAHyGogoS/8tZKsKzZVJ+VEMq7zCxbb447c1TYAH/HcJ0AAAAYAajBj//uTV2fmpHF/2+F9FtzAAKVSOYwAAAAKAGow4v/97CCzf/OcBIU3f4J7itpIRDVYhPpobwTnQ1vu0ABITpop4AAAAAaIeMhoiJ/AJHMQohDgSDRrhzmTFwATbJwcjAAAAAYIakGhF84F9ruP9uzOVgJFCDoAA17QWLAAAAAFAGpRYv/TNFgv9DxLIProAJENkGAAAAAFAGpR4l/SUsFXovGn4SOkAEwciNAAAAALSHlJaIjf5ARhtWb//HR/61LnmQK0J27A7oMKcq6kkwSvrFhr8hWYAPLs2SakAAAA0xtb292AAAAbG12aGQAAAAA51BtdedQbXUAAAJYAAACWAABAAABAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACAAAC2HRyYWsAAABcdGtoZAAAAAHnUG1151BtdQAAAAEAAAAAAAACWAAAAAAAAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAEAAAAAAQAAAAEAAAAAAACRlZHRzAAAAHGVsc3QAAAAAAAAAAQAAAlgAAAB4AAEAAAAAAlBtZGlhAAAAIG1kaGQAAAAA51BtdedQbXUAAAJYAAACWFXEAAAAAAAxaGRscgAAAAAAAAAAdmlkZQAAAAAAAAAAAAAAAENvcmUgTWVkaWEgVmlkZW8AAAAB921pbmYAAAAUdm1oZAAAAAEAAAAAAAAAAAAAACRkaW5mAAAAHGRyZWYAAAAAAAAAAQAAAAx1cmwgAAAAAQAAAbdzdGJsAAAAoXN0c2QAAAAAAAAAAQAAAJFhdmMxAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAEAAQABIAAAASAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAGP//AAAAJ2F2Y0MBZAAL/+EADCdkAAusVlDDeBBhFAEABCjuPLD9+PgAAAAACmZpZWwBAAAAAApjaHJtAAAAAAAYc3R0cwAAAAAAAAABAAAACgAAADwAAABgY3R0cwAAAAAAAAAKAAAAAQAAAHgAAAABAAABLAAAAAEAAAB4AAAAAQAAAAAAAAABAAAAPAAAAAEAAAEsAAAAAQAAAHgAAAABAAAAAAAAAAEAAAA8AAAAAQAAAHgAAAAUc3RzcwAAAAAAAAABAAAAAQAAABZzZHRwAAAAACAQEBgYEBAYGBAAAAAcc3RzYwAAAAAAAAABAAAAAQAAAAoAAAABAAAAPHN0c3oAAAAAAAAAAAAAAAoAAABmAAAAKAAAACMAAAAcAAAALAAAAB4AAAAcAAAAGAAAABgAAAAxAAAAFHN0Y28AAAAAAAAAAQAAACw=',
      ),
      0,
      4,
      0,
      0,
      ...'free'.codeUnits,
      ...Uint8List(262136),
    ]);
    int offset = 0;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(clipChannel, (
      call,
    ) async {
      if (call.method != 'readVideo') return null;
      final end = (offset + 131072).clamp(0, raw.length);
      final chunk = raw.sublist(offset, end);
      offset = end;
      return chunk;
    });
    await diaryRows(
      owner,
      appendActive: () => true,
      append: {...sample, '_clip': (Uri url) async {}},
    );
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      clipChannel,
      null,
    );
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    Future<void> hit(Finder f) async {
      for (int i = 0; i < 80 && !t.any(f); i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(f, findsWidgets);
      await Scrollable.ensureVisible(t.element(f.last), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(f.last);
      await t.pumpAndSettle();
    }

    await hit(find.byTooltip('提醒与免打扰'));
    await hit(find.byTooltip('免费额度'));
    await hit(find.text('核对同步和备份内容'));
    await hit(find.text('个人备份 · 私人日记'));
    Future<String> submit() async {
      await hit(find.text('创建秧秧备份'));
      for (
        int i = 0;
        i < 80 && !t.any(find.byKey(const ValueKey("recovery-code")));
        i++
      ) {
        await t.pump(const Duration(milliseconds: 100));
      }
      final code = t
          .widget<Text>(find.byKey(const ValueKey('recovery-code')))
          .data!;
      await hit(find.textContaining('已抄录'));
      await t.pumpAndSettle();
      for (final value in ['wrong', code]) {
        await Scrollable.ensureVisible(
          t.element(find.byType(TextField)),
          alignment: 0.5,
        );
        await t.pumpAndSettle();
        await t.enterText(find.byType(TextField), value);
        await t.pump();
        await hit(find.text("确认并传输"));
        await t.pumpAndSettle();
        if (value != code) expect(find.text('密钥不一致'), findsOneWidget);
      }
      return code;
    }

    await hit(find.text("创建秧秧备份"));
    for (int i = 0; i < 60 && !t.any(find.textContaining('缺件 2')); i++) {
      await t.pump(const Duration(milliseconds: 150));
    }
    expect(find.textContaining('缺件 2'), findsOneWidget);
    expect(
      (await repo.authenticated((a, t) => a.backupIndex(t))).entries,
      isEmpty,
    );
    await hit(find.text('照片存到云'));
    await hit(find.text('视频存到云'));
    final code = await submit();
    for (
      int i = 0;
      i < 60 && find.textContaining('缺件 0').evaluate().isEmpty;
      i++
    ) {
      await t.pump(const Duration(milliseconds: 200));
    }
    expect(
      find.textContaining('缺件 0'),
      findsOneWidget,
      reason: t
          .widgetList<Text>(find.byType(Text))
          .map((v) => v.data)
          .where(
            (s) =>
                s != null &&
                (s.contains('备份') || s.contains('核对') || s.contains('一致')),
          )
          .join(','),
    );
    final reader = ApiClient(Transport());
    final token = (await testSession(reader, phone, '虚构')).token;
    final here = (await reader.deviceBoard(token)).here;
    expect(here.trusted, isFalse);
    await expectLater(reader.backupIndex(token), throwsA(isA<ApiFailure>()));
    await repo.authenticated(
      (a, t) => a.approveDevice(
        DeviceApproval(password: testPassword, recover: false, code: here.code),
        t,
      ),
    );
    final info = (await reader.backupIndex(token)).entries.single;
    expect(info.total, greaterThan(1));
    expect(info.verifiedAt, 0);
    final bytes = BytesBuilder();
    final actual = await verifyArchive(
      info,
      owner,
      code,
      (req) => reader.backupBlock(req, token),
      inspect: bytes.add,
    );
    final clear = bytes.takeBytes();
    expect(actual, sha256.convert(clear));
    final text = utf8.decode(clear);
    for (final secret in ['排除', code, token, testPassword]) {
      expect(text.contains(secret), isFalse);
    }
    final items = jsonDecode(text)['items'] as List;
    expect(items.length, 2);
    expect(items.every((r) => r['body'] == '虚构日记'), isTrue);
    expect(
      items.singleWhere((r) => r['photo'] != null)['photo'] == png,
      isTrue,
    );
    expect(
      items.singleWhere((r) => r['photo'] != null)['photoHash'],
      sha256.convert(utf8.encode(png)).toString(),
    );
    final video = items.singleWhere((r) => r['clip'] != null);
    expect(video['clip'] == base64Encode(raw), isTrue);
    expect(video['video'], sha256.convert(raw).toString());

    expect(text.contains('虚构家庭文字'), isFalse);
    await hit(find.byKey(ValueKey('backup-${family.family}')));
    await hit(find.text('创建秧秧备份').last);
    for (int i = 0; i < 60 && !t.any(find.textContaining('缺件 0')); i++) {
      await t.pump(const Duration(milliseconds: 150));
    }
    expect(find.textContaining('缺件 0'), findsOneWidget);

    final index = await repo.authenticated((a, t) => a.backupIndex(t));
    expect(index.entries.length, 2);
    final shared = index.entries.singleWhere((e) => e.scope == family.family);
    final familyBytes = BytesBuilder();
    await repo.authenticated(
      (a, t) => verifyArchive(
        shared,
        owner,
        '',
        (r) => a.backupBlock(r, t),
        inspect: familyBytes.add,
      ),
    );
    final doc = jsonDecode(utf8.decode(familyBytes.takeBytes()));
    expect(doc['items'].single['body'], '虚构家庭文字');
    expect((await peerApi.backupIndex(peer.token)).entries, isEmpty);
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpAndSettle();
    final offline = IdentityRepository(
      ApiClient(_Offline()),
      const FlutterSecureStorage(
        iOptions: IOSOptions(
          accessibility: KeychainAccessibility.unlocked_this_device,
        ),
      ),
    );
    final restarted = ProviderContainer(
      overrides: [identityProvider.overrideWithValue(offline)],
    );
    addTearDown(restarted.dispose);
    expect(await offline.diaryOwner(), owner);
    expect(
      (await diaryRows(owner)).where((e) => e['body'] == '虚构日记').length,
      2,
    );
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: restarted,
        child: const YangYangApp(),
      ),
    );
    await hit(find.byTooltip('提醒与免打扰'));
    await hit(find.byTooltip('免费额度'));
    await hit(find.text('核对同步和备份内容'));
    for (int i = 0; i < 60 && !t.any(find.textContaining('范围待核对')); i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.textContaining('范围待核对'), findsOneWidget);
    expect(find.text('创建秧秧备份'), findsNothing);
    reader.transport.close();
  });
}

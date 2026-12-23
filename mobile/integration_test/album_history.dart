import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';

import 'accounts.dart';

// Run only against a temporary service with mock child registration consent.
Future<void> endAlbum(
  ApiClient api,
  SignIn author,
  PhotoScope scope,
  String suffix,
  String png,
  String digest,
  PhotoTarget receiver,
) async {
  final token = author.token;
  final family = scope.family;
  final permit = await api.checkChildRegistration(
    RosterCheck(familyId: family, rosterVersion: 1),
    token,
  );
  await api.registerChild(
    ChildRequest(
      familyId: family,
      rosterVersion: 1,
      consentId: permit.consentId,
      requestId: const Uuid().v4(),
      nickname: '小禾',
      parentRole: 'mother',
    ),
    token,
  );
  const roles = [
    'maternal_grandmother',
    'maternal_grandfather',
    'paternal_grandfather',
    'paternal_grandmother',
  ];
  Future<FamilyOverview> home() async =>
      (await api.myFamilies(token)).items.single;
  for (var i = 0; i < roles.length; i++) {
    final elder = await testSession(api, '139$suffix${i + 3}', '同名长辈');
    final h = await home();
    final invite = await api.inviteElder(
      ElderRequest(
        familyId: family,
        childRef: h.children.single.childRef,
        rosterVersion: h.rosterVersion,
        yangyangId: elder.profile.yangyangId,
        role: roles[i],
        requestId: const Uuid().v4(),
      ),
      token,
    );
    await api.decideElder(
      ElderDecision(invitationId: invite.invitationId, decision: 'accept'),
      elder.token,
    );
    if (i == 0) continue;
    final ref = (await api.localFamilies(elder.token)).items.single.member;
    final target = (await api.photoBoard(
      scope,
      token,
    )).devices.singleWhere((d) => d.member == ref);
    final asset = const Uuid().v4();
    Future<PhotoInfo> grant(int v) => api.changePhoto(
      PhotoChange(
        family: family,
        member: scope.member,
        recipient: ref,
        target: target.target,
        asset: asset,
        version: v,
        access: v == 0 ? 'preview' : 'revoked',
        data: v == 0 ? png : '',
        digest: digest,
      ),
      token,
    );
    await grant(0);
    if (i == 2) await grant(1);
  }
  await api.managePartnership(
    PartnershipAction(
      familyId: family,
      action: 'end',
      rosterVersion: (await home()).rosterVersion,
    ),
    token,
  );
  final result = await api.coupleBoard(scope, token);
  expect(result.ended, isTrue);
  expect(result.contacts.length, 4);
  for (var i = 0; i < 4; i++) {
    final row = result.contacts.singleWhere((r) => r.role == roles[i]);
    expect(row.sent, i.isOdd ? 1 : 0);
    expect(row.revoked, i == 2 ? 1 : 0);
  }
  expect(
    (await api.photoBoard(
      scope,
      token,
    )).devices.any((d) => d.member == receiver.member),
    isFalse,
  );
  await expectLater(
    api.changePhoto(
      PhotoChange(
        family: family,
        member: scope.member,
        recipient: receiver.member,
        target: receiver.target,
        asset: const Uuid().v4(),
        version: 0,
        access: 'original',
        data: png,
        digest: digest,
      ),
      token,
    ),
    throwsA(isA<ApiFailure>()),
  );
}

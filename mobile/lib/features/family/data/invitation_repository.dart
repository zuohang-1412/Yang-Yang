import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../api/client.g.dart';
import '../../identity/data/identity_repository.dart';

final invitationProvider = Provider.autoDispose<InvitationRepository>(
  (ref) => InvitationRepository(ref.watch(identityProvider)),
);

class InvitationRepository {
  InvitationRepository(this._identity);
  final IdentityRepository _identity;

  Future<Profile> lookupElder(ElderCandidate body) =>
      _identity.authenticated((api, token) => api.lookupElder(body, token));
  Future<ElderInvitation> inviteElder(ElderRequest body) =>
      _identity.authenticated((api, token) => api.inviteElder(body, token));
  Future<ElderInvitation> decideElder(ElderInvitation item, String decision) =>
      _identity.authenticated(
        (api, token) => api.decideElder(
          ElderDecision(invitationId: item.invitationId, decision: decision),
          token,
        ),
      );

  Future<Profile> lookup(String id) => _identity.authenticated(
    (api, token) => api.lookupPartner(PartnerLookup(yangyangId: id), token),
  );

  Future<PartnerInvitation> send(String id, String requestId) =>
      _identity.authenticated(
        (api, token) => api.invitePartner(
          PartnerRequest(
            yangyangId: id,
            requestId: requestId,
            intent: 'new_family',
          ),
          token,
        ),
      );

  Future<FamilyOverview> accept(String invitationId) => _identity.authenticated(
    (api, token) =>
        api.acceptPartner(InvitationAction(invitationId: invitationId), token),
  );

  Future<PartnerInvitation> decline(String id) => _identity.authenticated(
    (api, token) =>
        api.declinePartner(InvitationAction(invitationId: id), token),
  );

  Future<PartnerInvitation> withdraw(String id) => _identity.authenticated(
    (api, token) =>
        api.withdrawPartner(InvitationAction(invitationId: id), token),
  );

  Future<
    ({
      List<PartnerInvitation> invites,
      List<PartnerInvitation> history,
      List<FamilyOverview> families,
      List<ElderInvitation> elders,
      List<ElderFamily> elderFamilies,
    })
  >
  list() => _identity.authenticated((api, token) async {
    final invites = await api.myInvitations(token);
    final elders = await api.myElderInvitations(token);
    final homes = await api.myFamilies(token);
    final joined = await api.myElderFamilies(token);
    // 两次读取之间另一台设备可能已接受邀请。已建家的伴侣不再显示为待确认。
    final partners = {
      for (final home in homes.items)
        for (final member in home.members)
          if (member.relation == 'partner') member.profile.yangyangId,
    };
    return (
      invites: invites.items
          .where((i) => !partners.contains(i.partner.yangyangId))
          .toList(),
      history: invites.history.where((i) => i.status != 'accepted').toList(),
      families: homes.items,
      elders: elders.items
          .where(
            (item) => item.direction == 'sent' || item.status != 'accepted',
          )
          .toList(),
      elderFamilies: joined.items,
    );
  });
}

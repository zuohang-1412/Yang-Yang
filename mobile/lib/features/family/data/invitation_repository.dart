import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../api/client.g.dart';
import '../../identity/data/identity_repository.dart';

final invitationProvider = Provider.autoDispose<InvitationRepository>(
  (ref) => InvitationRepository(ref.watch(identityProvider)),
);

class InvitationRepository {
  InvitationRepository(this._identity);
  final IdentityRepository _identity;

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

  Future<List<PartnerInvitation>> list() async {
    final result = await _identity.authenticated(
      (api, token) => api.myInvitations(token),
    );
    return result.items;
  }
}

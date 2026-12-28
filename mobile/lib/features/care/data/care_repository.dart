import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../api/client.g.dart';
import '../../identity/data/identity_repository.dart';

final careProvider = Provider.autoDispose<CareRepository>(
  (ref) => CareRepository(ref.watch(identityProvider)),
);

class CareRepository {
  CareRepository(this._identity);
  final IdentityRepository _identity;

  Future<CareOptions> options() =>
      _identity.authenticated((api, token) => api.careOptions(token));
  Future<CareInvitations> grants([String? family]) => _identity.authenticated(
    (api, token) => family == null
        ? api.careGrants(token)
        : api.householdCare(CareHousehold(familyId: family), token),
  );
  Future<CareInvitation> invite(CareRequest request) =>
      _identity.authenticated((api, token) => api.inviteCare(request, token));
  Future<CareInvitation> decide(CareInvitation grant, bool accept) =>
      _identity.authenticated(
        (api, token) => api.decideCare(
          CareDecision(
            grantId: grant.grantId,
            decision: accept ? 'accept' : 'decline',
          ),
          token,
        ),
      );
  Future<CareInvitation> take(CareInvitation grant) => _identity.authenticated(
    (api, token) => api.takeCare(CareRevocation(grantId: grant.grantId), token),
  );
  Future<CareInvitation> revoke(CareInvitation grant) =>
      _identity.authenticated(
        (api, token) =>
            api.revokeCare(CareRevocation(grantId: grant.grantId), token),
      );
  Future<CareView> view(CareInvitation grant) => _identity.authenticated(
    (api, token) => api.viewCare(
      CareScope(grantId: grant.grantId, category: grant.category),
      token,
    ),
  );
  Future<SampleReceipt> record(
    CareInvitation grant,
    String requestId,
    int occurredMs,
  ) => _identity.authenticated(
    (api, token) => api.recordSample(
      SampleRequest(
        grantId: grant.grantId,
        category: grant.category,
        requestId: requestId,
        occurredMs: occurredMs,
      ),
      token,
    ),
  );
}

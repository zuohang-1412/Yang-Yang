import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../api/client.g.dart';
import '../../identity/data/identity_repository.dart';

final parentRepositoryProvider = Provider.autoDispose<ParentRepository>(
  (ref) => ParentRepository(ref.watch(identityProvider)),
);

class ParentRepository {
  ParentRepository(this._identity);
  final IdentityRepository _identity;

  Future<SoloParentInbox> inbox() =>
      _identity.authenticated((api, token) => api.soloParentInbox(token));

  Future<Profile> lookup(FamilyOverview home, ChildSummary child, String id) =>
      _identity.authenticated(
        (api, token) => api.lookupSoloParent(
          ParentCandidate(
            familyId: home.familyId,
            rosterVersion: home.rosterVersion,
            childRef: child.childRef,
            recipientId: id,
          ),
          token,
        ),
      );

  Future<ParentResult> invite(
    FamilyOverview home,
    ChildSummary child,
    Profile recipient, {
    required bool joint,
  }) => _identity.authenticated(
    (api, token) => api.inviteParent(
      ParentRequest(
        familyId: home.familyId,
        rosterVersion: home.rosterVersion,
        childRef: child.childRef,
        requestId: const Uuid().v4(),
        recipientId: recipient.yangyangId,
        kind: joint ? 'joint_basic' : 'parent',
      ),
      token,
    ),
  );

  Future<ParentResult> decide(ParentNotice notice, String decision) =>
      _identity.authenticated(
        (api, token) => api.decideParent(
          ParentDecision(invitationId: notice.invitationId, decision: decision),
          token,
        ),
      );
}

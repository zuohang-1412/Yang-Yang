import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../api/client.g.dart';
import '../../identity/data/identity_repository.dart';

final relationsProvider = Provider.autoDispose<RelationsRepository>(
  (ref) => RelationsRepository(ref.watch(identityProvider)),
);

class RelationsRepository {
  RelationsRepository(this._identity);
  final IdentityRepository _identity;
  Future<RelationMap> load(String familyId) => _identity.authenticated(
    (api, token) =>
        api.familyRelations(HouseholdSelection(familyId: familyId), token),
  );

  Future<LabelResult> save(
    RelationMap graph,
    RelationMember target,
    String label,
  ) => _identity.authenticated(
    (api, token) => api.setMemberLabel(
      LabelChange(
        familyId: graph.familyId,
        rosterVersion: graph.rosterVersion,
        memberRef: target.memberRef,
        label: label,
      ),
      token,
    ),
  );
}

import '../../../api/client.g.dart';
import '../../../api/transport.dart';
import '../../identity/data/identity_repository.dart';

/// Group only verified single-member households. No local visibility flag
/// changes membership, and an incomplete roster always stays in the main list.
Future<Set<String>> soloHouseholds(
  IdentityRepository identity,
  String owner,
  List<FamilyOverview> homes,
) async {
  final ids = <String>{};
  final candidates = homes.where(
    (h) =>
        h.children.isEmpty &&
        h.members.length == 1 &&
        h.members.single.relation == 'me' &&
        h.members.single.profile.yangyangId == owner,
  );
  if (candidates.isEmpty) return ids;
  // The overview can omit members. Require the complete, matching roster.
  try {
    await identity.authenticated((api, token) async {
      final rosters = await api.myRosters(token);
      final grants = await api.contentList(token);
      for (final h in candidates) {
        final id = h.familyId;
        if (!rosters.items.any(
              (r) =>
                  r.familyId == id &&
                  r.founder &&
                  r.rosterVersion == h.rosterVersion &&
                  r.people.length == 1 &&
                  !r.people.single.child,
            ) ||
            grants.items.any((g) => g.familyId == id && g.grants.isNotEmpty)) {
          continue;
        }
        ids.add(id);
      }
    });
  } on ApiFailure catch (e) {
    if (e.code == 'sign_in_required') rethrow;
    // Keep all homes visible if the extra eligibility check is unavailable.
  }
  return ids;
}

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../api/client.g.dart';
import '../../../api/transport.dart';
import '../../identity/data/identity_repository.dart';

final childRegistrationProvider =
    Provider.autoDispose<ChildRegistrationRepository>(
      (ref) => ChildRegistrationRepository(ref.watch(identityProvider)),
    );

class ChildRegistrationRepository {
  ChildRegistrationRepository(this._identity);
  final IdentityRepository _identity;

  Future<ProfileReview> review(FamilyOverview home, List<String> refs) =>
      _identity.authenticated(
        (api, token) => api.checkChildProfiles(
          ProfileCheck(
            familyId: home.familyId,
            rosterVersion: home.rosterVersion,
            children: [for (final ref in refs) ChildSelection(childRef: ref)],
          ),
          token,
        ),
      );

  Future<FamilyOverview> reload(String familyId) =>
      _identity.authenticated((api, token) async {
        final homes = await api.myFamilies(token);
        return homes.items.firstWhere(
          (item) => item.familyId == familyId,
          orElse: () => throw const ApiFailure('family_unavailable'),
        );
      });

  Future<RegistrationResult> register(
    ConfirmedChild request, {
    required FamilyOverview? home,
    Profile? recipient,
  }) => _identity.authenticated(
    (api, token) => home == null
        ? api.confirmSoloChild(request, token)
        : api.confirmFamilyChild(
            ConfirmedFamilyChild(
              familyId: home.familyId,
              rosterVersion: home.rosterVersion,
              requestId: request.requestId,
              nickname: request.nickname,
              parentRole: request.parentRole,
              birthday: request.birthday,
              guardianConsent: request.guardianConsent,
              recipientId: recipient?.yangyangId ?? '',
            ),
            token,
          ),
  );
}

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../api/client.g.dart';
import '../../identity/data/identity_repository.dart';

final childReviewProvider = Provider.autoDispose<ChildReviewRepository>(
  (ref) => ChildReviewRepository(ref.watch(identityProvider)),
);

typedef ReviewOverview = ({
  List<ChildAuthorization> grants,
  List<ChildAuthorization> suspended,
  ChildReviews reviews,
});

class ChildReviewRepository {
  ChildReviewRepository(this._identity);
  final IdentityRepository _identity;

  Future<ReviewOverview> read() => _identity.authenticated((api, token) async {
    final grants = await api.myChildAuthorizations(token);
    final reviews = await api.myChildReviews(token);
    return (
      grants: grants.items,
      suspended: grants.suspended,
      reviews: reviews,
    );
  });

  Future<ReviewProgress> request(ReviewProposal item, String reason) =>
      _identity.authenticated(
        (api, token) => api.requestChildReview(
          ReviewRequest(
            invitationId: item.invitationId,
            reason: reason,
            requestId: const Uuid().v4(),
          ),
          token,
        ),
      );

  Future<ReviewProgress> withdraw(ChildAuthorization grant) =>
      _identity.authenticated(
        (api, token) => api.withdrawChildAuthorization(
          WithdrawalRequest(
            authorizationRef: grant.authorizationRef,
            requestId: const Uuid().v4(),
          ),
          token,
        ),
      );

  Future<ReviewProgress> respond(ReviewProgress item, String action) =>
      _identity.authenticated(
        (api, token) => api.respondChildReview(
          ReviewAction(
            caseId: item.caseId,
            version: item.version,
            action: action,
            requestId: const Uuid().v4(),
          ),
          token,
        ),
      );
}

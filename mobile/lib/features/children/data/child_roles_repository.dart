import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../api/client.g.dart';
import '../../identity/data/identity_repository.dart';

final childRolesProvider = FutureProvider.autoDispose<List<ChildRoles>>((ref) {
  final repo = ChildRolesRepository(ref.watch(identityProvider));
  return repo.list();
});

class ChildRolesRepository {
  ChildRolesRepository(this._identity);

  final IdentityRepository _identity;

  Future<List<ChildRoles>> list() async {
    final result = await _identity.authenticated(
      (api, token) => api.myChildRoles(token),
    );
    return result.items;
  }
}

import 'dart:async';

import '../../../api/transport.dart';
import '../../identity/data/identity_repository.dart';

// Only one outstanding check per open record page. Never submit local input here.
class ShiftWatch {
  ShiftWatch(this.repo, this.target, this.live, this.close, this.offline) {
    _schedule();
  }
  final IdentityRepository repo;
  final String target;
  final bool Function() live;
  final void Function() close, offline;
  Timer? timer;
  void cancel() => timer?.cancel();
  void _schedule() => timer = Timer(const Duration(seconds: 5), _check);
  Future<void> _check() async {
    if (!live()) return;
    try {
      await repo.authenticated((api, token) async {
        if (!live()) return;
        final grants = await api.careGrants(token);
        if (!live()) return;
        final preview = target.startsWith('preview:');
        if (!grants.items.any(
          (g) =>
              g.grantId == (preview ? target.substring(8) : target) &&
              (g.status == 'accepted' || (preview && g.status == 'pending')),
        )) {
          close();
        }
      });
    } catch (e) {
      if (!live()) return;
      if (e is ApiFailure && e.code == 'network') {
        offline();
      } else {
        close();
      }
    }
    if (live()) _schedule();
  }
}

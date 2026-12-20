import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import '../../../api/client.g.dart';
import '../../../api/transport.dart';

final identityProvider = Provider.autoDispose<IdentityRepository>((ref) {
  final client = http.Client();
  ref.onDispose(client.close);
  return IdentityRepository(
    ApiClient(Transport(client)),
    const FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    ),
  );
});

class IdentityRepository {
  IdentityRepository(this._api, this._store);

  final ApiClient _api;
  final FlutterSecureStorage _store;
  static final sessionRevision = ValueNotifier(0);
  static const _sessionKey = 'yangyang.development.session';

  Future<T> authenticated<T>(
    Future<T> Function(ApiClient, String) request,
  ) async {
    final token = await _store.read(key: _sessionKey);
    if (token == null) throw const ApiFailure('sign_in_required');
    return request(_api, token);
  }

  // Repositories share the device slot. Serialize mutations across instances.
  static Future<void>? _writes;
  Future<void> _change(Future<void> Function() work) {
    final next = (_writes ?? Future<void>.value()).then((_) => work());
    final tail = next.catchError((Object _) {});
    _writes = tail;
    tail.then((_) {
      if (identical(_writes, tail)) _writes = null;
    });
    return next;
  }

  Future<void> _clear(int revision) => _change(() async {
    if (revision != sessionRevision.value) return;
    await _store.delete(key: _sessionKey);
    sessionRevision.value++;
  });

  Future<Profile?> restore() async {
    final revision = sessionRevision.value;
    final token = await _store.read(key: _sessionKey);
    if (token == null) return null;
    try {
      final profile = await _api.myProfile(token);
      return revision == sessionRevision.value ? profile : null;
    } on ApiFailure catch (e) {
      if (e.code != 'sign_in_required') rethrow;
      await _clear(revision);
      return null;
    }
  }

  Future<PhoneChallenge> sendCode(String phone) =>
      _api.sendCode(PhoneRequest(phone: phone));

  Future<({Profile profile, bool created})> verify(
    PhoneChallenge challenge,
    String code,
    String nickname,
  ) async {
    final session = await _api.verifyCode(
      VerifyRequest(
        challengeId: challenge.challengeId,
        code: code,
        nickname: nickname.trim(),
        device: defaultTargetPlatform == TargetPlatform.iOS ? 'ios' : 'android',
      ),
    );
    return saveSession(session);
  }

  Future<SignIn> recoverPhone(PhoneRecovery body) => _api.recoverPhone(body);
  Future<SignIn> recoverReview(ReviewRecovery body) => _api.recoverReview(body);
  Future<BindingItem> preview(String code, String nickname) =>
      _api.previewBinding(CodeCheck(code: code, nickname: nickname));
  Future<BindingItem> accept(AcceptBinding body) => _api.acceptBinding(body);
  Future<SignIn> childLogin(String id, String password) => _api.childLogin(
    ChildLogin(
      publicId: id,
      password: password,
      device: defaultTargetPlatform == TargetPlatform.iOS ? 'ios' : 'android',
    ),
  );

  Future<({Profile profile, bool created})> saveSession(SignIn session) async {
    try {
      await _change(() async {
        await _store.write(key: _sessionKey, value: session.token);
        sessionRevision.value++;
      });
    } catch (_) {
      await _api.signOut(session.token);
      rethrow;
    }
    return (profile: session.profile, created: session.created);
  }

  Future<void> signOut() async {
    final revision = sessionRevision.value;
    final token = await _store.read(key: _sessionKey);
    if (token == null || revision != sessionRevision.value) return;
    try {
      await _api.signOut(token);
    } on ApiFailure catch (e) {
      if (e.code != 'sign_in_required') rethrow;
    }
    await _clear(revision);
  }
}

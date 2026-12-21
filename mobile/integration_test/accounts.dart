import 'dart:io';

import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

// Isolated integration fixtures only. Repeated test launches must use the original password.
const testPassword = 'fictional-integration-only';

Future<({Profile profile, bool created})> testAccount(
  IdentityRepository repo,
  String phone,
  String name,
) async {
  try {
    return await repo.register(phone, testPassword, name);
  } on ApiFailure catch (error) {
    if (error.code != 'phone_unavailable') rethrow;
    return repo.login(phone, testPassword);
  }
}

Future<SignIn> testSession(ApiClient api, String phone, String name) async {
  final device = Platform.operatingSystem;
  try {
    return await api.register(
      Registration(
        phone: phone,
        password: testPassword,
        nickname: name,
        device: device,
      ),
    );
  } on ApiFailure catch (error) {
    if (error.code != 'phone_unavailable') rethrow;
    return api.login(
      PasswordLogin(phone: phone, password: testPassword, device: device),
    );
  }
}

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../api/client.g.dart';
import '../api/transport.dart';
import 'identity/data/identity_repository.dart';

const serverRecordsEnabled = bool.fromEnvironment('YY_SERVER_RECORDS');

final accountStorage = IdentityRepository(
  ApiClient(Transport()),
  const FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.unlocked_this_device,
    ),
  ),
);

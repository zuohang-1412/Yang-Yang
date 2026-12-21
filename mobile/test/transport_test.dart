import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/api/transport.dart';

void main() {
  test('仅允许 HTTPS 服务或调试时的本机服务', () {
    const path = '/v1/sessions';
    expect(
      Transport.endpoint('https://example.org', path).toString(),
      'https://example.org/v1/sessions',
    );
    expect(Transport.endpoint('http://127.0.0.1:18752', path).port, 18752);
    for (final url in [
      '',
      'http://example.org',
      'https://user:password@example.org',
      'https://example.org/service',
      'https://example.org?flag=1',
    ]) {
      expect(() => Transport.endpoint(url, path), throwsA(isA<ApiFailure>()));
    }
  });
}

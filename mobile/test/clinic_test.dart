import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/children/presentation/clinic.dart';

void main() {
  test('按本地日历跨日，约定过期仍待核对', () {
    expect(clinicStatus('2030-01-04', DateTime(2030, 1, 3, 23, 59)), '下次门诊');
    expect(clinicStatus('2030-01-04', DateTime(2030, 1, 4, 23, 59)), '今天门诊');
    expect(clinicStatus('2030-01-04', DateTime(2030, 1, 5)), '待核对');
  });
}

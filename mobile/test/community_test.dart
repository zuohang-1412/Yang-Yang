import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/identity/presentation/community.dart';

void main() {
  test('空身份不回填，公开预览拒绝私人素材和内部编号', () {
    const blank = CommunityPreview(
      publicId: '',
      alias: '',
      portrait: '',
      intro: '',
    );
    expect(checkedCommunity(blank), isNull);
    final data = {
      'publicId': 'cm_${'a' * 32}',
      'alias': '晚风',
      'portrait': '松树',
      'intro': '喜欢散步',
    };
    expect(checkedCommunity(CommunityPreview.fromJson(data))!.toJson(), data);
    for (final field in data.keys) {
      expect(
        () => checkedCommunity(
          CommunityPreview.fromJson({...data, field: '/private/代管/孩子原话.m4a'}),
        ),
        throwsFormatException,
      );
    }
  });
}

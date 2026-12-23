import 'dart:convert';
import 'dart:typed_data';

/// Only the nickname belongs to the server profile. This record stays local.
class LocalProfile {
  const LocalProfile({
    this.avatar = 'he',
    this.photo,
    this.bio = '',
    this.city = '',
    this.interests = '',
  });

  static const avatars = {
    'he': '小禾',
    'yuan': '阿远',
    'dou': '豆豆',
    'grandma': '姥姥',
    'grandpa': '姥爷',
    'nai': '奶奶',
    'ye': '爷爷',
  };
  final String avatar, bio, city, interests;
  final Uint8List? photo;

  String encode() => jsonEncode({
    'avatar': avatar,
    if (photo != null) 'photo': base64Encode(photo!),
    'bio': bio,
    'city': city,
    'interests': interests,
  });

  factory LocalProfile.decode(String raw) {
    final data = jsonDecode(raw) as Map<String, dynamic>;
    final avatar = data['avatar'] as String;
    if (!avatars.containsKey(avatar)) throw const FormatException();
    return LocalProfile(
      avatar: avatar,
      photo: data['photo'] == null
          ? null
          : base64Decode(data['photo'] as String),
      bio: data['bio'] as String,
      city: data['city'] as String,
      interests: data['interests'] as String,
    );
  }
}

import 'dart:io';

final experienceRecovery = cleanExperiencePreviews(Directory.systemTemp);

Future<void> cleanExperiencePreviews(Directory root) async {
  if (!Platform.isIOS && !Platform.isAndroid) return;
  try {
    for (final dir
        in root.listSync(followLinks: false).whereType<Directory>()) {
      if (!RegExp(r'^(yy-)?experience-[a-zA-Z0-9]{6}$')
          .hasMatch(dir.path.split('/').last)) {
        continue;
      }
      try {
        final file = File('${dir.path}/preview.mp4');
        if (await file.exists()) await file.delete();
        await dir.delete();
      } on FileSystemException {
        continue;
      }
    }
  } on FileSystemException {
    return;
  }
}

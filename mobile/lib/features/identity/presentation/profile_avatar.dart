import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../../../app/design.dart';
import '../data/identity_repository.dart';
import '../data/local_profile.dart';

final localProfileProvider = FutureProvider.autoDispose
    .family<LocalProfile, (String, int)>(
      (ref, key) => ref.watch(identityProvider).localProfile(key.$1),
    );

AvatarChoice? accountPortrait(String preset, String photo) =>
    LocalProfile.avatars.containsKey(preset)
    ? (avatar: preset, photo: photo.isEmpty ? null : base64Decode(photo))
    : null;

final publishedAvatarProvider = FutureProvider.autoDispose
    .family<AvatarChoice?, (String, int, String, String)>((ref, key) async {
      final portrait = accountPortrait(key.$3, key.$4);
      if (portrait != null) return portrait;
      final repo = ref.watch(identityProvider);
      final data = await ref.watch(
        localProfileProvider((key.$1, key.$2)).future,
      );
      if (data.photo == null && data.avatar == 'he') return null;
      final updated = await repo.updateProfile(
        key.$1,
        (api, token) => api.initializeFamilyAvatar(
          FamilyAvatar(
            avatar: data.avatar,
            photo: data.photo == null ? '' : base64Encode(data.photo!),
          ),
          token,
        ),
      );
      return accountPortrait(updated.avatar, updated.avatarPhoto);
    });

class ProfileAvatar extends StatelessWidget {
  const ProfileAvatar({
    super.key,
    required this.owner,
    required this.size,
    this.preset = '',
    this.photo = '',
  });
  final String owner, preset, photo;
  final double size;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: IdentityRepository.sessionRevision,
    builder: (_, revision, _) => Consumer(
      builder: (_, ref, _) {
        final data = ref
            .watch(localProfileProvider((owner, revision)))
            .asData
            ?.value;
        final published = ref
            .watch(publishedAvatarProvider((owner, revision, preset, photo)))
            .asData
            ?.value;
        return AvatarImage(
          size: size,
          avatar: published?.avatar ?? data?.avatar ?? 'he',
          photo: published == null ? data?.photo : published.photo,
        );
      },
    ),
  );
}

class AvatarImage extends StatelessWidget {
  const AvatarImage({
    super.key,
    required this.avatar,
    required this.size,
    this.photo,
  });
  final String avatar;
  final double size;
  final Uint8List? photo;
  @override
  Widget build(BuildContext context) {
    Widget preset() => Image.asset(
      'assets/avatar_$avatar.png',
      fit: BoxFit.cover,
      excludeFromSemantics: true,
    );
    return SizedBox.square(
      dimension: size,
      child: ClipOval(
        child: photo == null
            ? preset()
            : Image.memory(
                photo!,
                fit: BoxFit.cover,
                excludeFromSemantics: true,
                errorBuilder: (_, _, _) => preset(),
              ),
      ),
    );
  }
}

const _photoError = '请选择 12 MB 以内的 JPG、PNG 或 WebP 图片。';

/// Decode just the first frame, crop to a square and re-encode without EXIF.
Future<Uint8List> readAvatar(XFile file) async {
  const maxBytes = 12 * 1024 * 1024;
  if (await file.length() > maxBytes) throw const FormatException(_photoError);
  final bytes = await file.readAsBytes();
  if (bytes.length < 12 ||
      bytes.length > maxBytes ||
      !(bytes[0] == 255 && bytes[1] == 216 && bytes[2] == 255 ||
          bytes[0] == 137 && String.fromCharCodes(bytes, 1, 4) == 'PNG' ||
          String.fromCharCodes(bytes, 0, 4) == 'RIFF' &&
              String.fromCharCodes(bytes, 8, 12) == 'WEBP')) {
    throw const FormatException(_photoError);
  }

  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  ui.Image? source, thumbnail;
  ui.Picture? picture;
  try {
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final w = descriptor.width, h = descriptor.height;
    if (w < 1 || h < 1 || w > 8192 || h > 8192 || w * h > 50 * 1000 * 1000) {
      throw const FormatException('图片尺寸过大，请选择不超过 5000 万像素、单边 8192 像素以内的照片。');
    }
    final scale = math.min(
      1.0,
      math.min(288 / math.min(w, h), 1024 / math.max(w, h)),
    );
    codec = await descriptor.instantiateCodec(
      targetWidth: math.max(1, (w * scale).round()),
      targetHeight: math.max(1, (h * scale).round()),
    );
    source = (await codec.getNextFrame()).image;
    final side = math.min(source.width, source.height);
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawImage(
      source,
      Offset((side - source.width) / 2, (side - source.height) / 2),
      ui.Paint(),
    );
    picture = recorder.endRecording();
    thumbnail = await picture.toImage(side, side);
    final output = await thumbnail.toByteData(format: ui.ImageByteFormat.png);
    if (output == null) throw const FormatException(_photoError);
    return Uint8List.sublistView(output);
  } finally {
    thumbnail?.dispose();
    picture?.dispose();
    source?.dispose();
    codec?.dispose();
    descriptor?.dispose();
    buffer.dispose();
  }
}

typedef AvatarChoice = ({String avatar, Uint8List? photo});

class AvatarPicker extends StatefulWidget {
  const AvatarPicker({super.key, required this.selected});
  final String? selected;
  @override
  State<AvatarPicker> createState() => _AvatarPickerState();
}

class _AvatarPickerState extends State<AvatarPicker> {
  bool busy = false;
  String? error;
  Future<void> pick() async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final file = await openFile(
        acceptedTypeGroups: [
          const XTypeGroup(
            label: '头像',
            extensions: ['png', 'jpeg', 'jpg', 'webp'],
            mimeTypes: ['image/png', 'image/jpeg', 'image/webp'],
            uniformTypeIdentifiers: [
              'public.jpeg',
              'public.png',
              'org.webmproject.webp',
            ],
          ),
        ],
      );
      if (!mounted || file == null) return;
      final photo = await readAvatar(file);
      if (mounted) {
        Navigator.pop<AvatarChoice>(context, (avatar: 'he', photo: photo));
      }
    } catch (e) {
      error = e is FormatException && e.message.startsWith('图片尺寸过大')
          ? e.message
          : _photoError;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text('更换头像', style: Leaf.title)),
              CloseButton(onPressed: () => Navigator.pop(context)),
            ],
          ),
          const SizedBox(height: 12),
          GridView.count(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            crossAxisCount: 4,
            mainAxisSpacing: 10,
            crossAxisSpacing: 8,
            children: [
              for (final entry in LocalProfile.avatars.entries)
                Center(
                  child: Tooltip(
                    message: entry.value,
                    child: Semantics(
                      selected: entry.key == widget.selected,
                      button: true,
                      child: InkResponse(
                        onTap: busy
                            ? null
                            : () => Navigator.pop<AvatarChoice>(context, (
                                avatar: entry.key,
                                photo: null,
                              )),
                        child: Stack(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(2),
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: entry.key == widget.selected
                                      ? Leaf.green
                                      : Colors.transparent,
                                  width: 2,
                                ),
                              ),
                              child: AvatarImage(avatar: entry.key, size: 60),
                            ),
                            if (entry.key == widget.selected)
                              const Positioned(
                                right: 0,
                                bottom: 0,
                                child: CircleAvatar(
                                  radius: 10,
                                  backgroundColor: Leaf.green,
                                  child: Icon(
                                    Icons.check_rounded,
                                    size: 14,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 20),
          FilledButton.tonal(
            onPressed: busy ? null : pick,
            child: Text(busy ? '正在处理…' : '从本机选择照片'),
          ),
          const SizedBox(height: 8),
          Text(
            error ?? '保存后，你和家人看到的是同一张头像。',
            style: Leaf.caption.copyWith(
              color: error == null ? Leaf.soft : Leaf.clay,
            ),
          ),
        ],
      ),
    ),
  );
}

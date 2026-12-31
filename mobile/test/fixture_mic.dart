import 'dart:async';
import 'dart:typed_data';

import 'package:record/record.dart';

// Replace only microphone input. The panel and native players stay real.
class FixtureMic extends RecordPlatform {
  @override
  Stream<RecordState> onStateChanged(String recorderId) => const Stream.empty();
  RecordConfig? last;
  bool allowed = false, recording = false;
  late StreamController<Uint8List> pcm;
  @override
  Future<void> create(String recorderId) async {}
  @override
  Future<bool> hasPermission(String recorderId, {bool request = true}) async =>
      allowed;
  @override
  Future<Stream<Uint8List>> startStream(
    String recorderId,
    RecordConfig config,
  ) async {
    last = config;
    recording = true;
    pcm = StreamController<Uint8List>();
    return pcm.stream;
  }

  @override
  Future<bool> isRecording(String recorderId) async => recording;
  @override
  Future<String?> stop(String recorderId) async {
    recording = false;
    await pcm.close();
    return null;
  }

  @override
  Future<void> dispose(String recorderId) async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

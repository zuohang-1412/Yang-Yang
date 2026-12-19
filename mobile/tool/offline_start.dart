// 仅供模拟器验证。阻断 Dart 的 HTTP 客户端和 TCP 连接，保留主机网络。
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:yangyang/main.dart' as client;

void main() {
  const offline = SocketException('离线启动验证');
  IOOverrides.runZoned(
    () => HttpOverrides.runZoned(() {
      debugPrint('秧秧离线验证已启用');
      client.main();
    }, createHttpClient: (_) => throw offline),
    socketConnect: (_, _, {sourceAddress, sourcePort = 0, timeout}) async =>
        throw offline,
    socketStartConnect: (_, _, {sourceAddress, sourcePort = 0}) async =>
        throw offline,
  );
}

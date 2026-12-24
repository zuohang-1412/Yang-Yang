import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:http/testing.dart' show MockClient;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../api/transport.dart';
import 'chat_vault.dart';
import 'identity/data/identity_repository.dart';

export 'chat_vault.dart' show silicon, ChatProvider;

// This client must never inherit family credentials, local QA trust or redirects.
final chatClientFactory = Provider<http.Client Function()>(
  (_) => http.Client.new,
);

class ChatIssue implements Exception {
  const ChatIssue(this.message);
  final String message;
}

bool validModel(String id) =>
    RegExp(r'^[A-Za-z0-9][A-Za-z0-9_.-]*(/[A-Za-z0-9][A-Za-z0-9_.-]*){0,3}$')
        .hasMatch(id) &&
    id.length <= 120 &&
    !id.startsWith('sk-');

bool validKey(String key) =>
    RegExp(r'^[A-Za-z0-9._~+/=-]{12,512}$').hasMatch(key);

// The app does not attach any records. Block common sensitive pasted values too.
bool sensitiveChat(String text) {
  final compact = text.replaceAll(RegExp(r'[\s\u200b-\u200d\ufeff]'), '');
  return RegExp(
    r'sk-[a-z\d_-]{6,}|bearer[a-z\d._-]{6,}|api[-_]?key[=:：]|密码[是为:：=]|口令[是为:：=]|验证码[是为:：=]?\d|私钥|身份证|病历|诊断报告|体检报告|病史|化验单|我的私人日记|精确位置|家庭住址|我家住|经度|纬度|我[家们]?(的)?(儿子|女儿|孩子|宝宝)|孩子的(名字|学校|住址|电话)|未成年人资料|YY\d{10}|1[3-9]\d{9}|\d{15,18}|[-+]?\d{1,3}\.\d{4,}[,，][-+]?\d{1,3}\.\d{4,}',
    caseSensitive: false,
  ).hasMatch(compact);
}

class ChatChoice {
  const ChatChoice(this.model, this.enabled);
  final String model;
  final bool enabled;
}

class ChatConnection {
  ChatConnection(this.repo, this.owner, this.createClient)
    : provider = silicon,
      revision = IdentityRepository.sessionRevision.value;

  // Production has no provider picker. Exercise switching only with a mock.
  @visibleForTesting
  ChatConnection.switched(
    ChatConnection previous,
    this.provider,
    MockClient Function() mock,
  ) : repo = previous.repo,
      owner = previous.owner,
      revision = previous.revision,
      createClient = mock {
    if (previous._closed || previous.provider == provider) throw _changed;
    previous.close();
    _needsKey = true;
  }
  bool _needsKey = false;
  final IdentityRepository repo;
  final String owner;
  final int revision;
  final ChatProvider provider;
  final http.Client Function() createClient;
  String get _key => ChatVault.slot(owner, provider);
  late final _slot = ChatVault.access(_key);
  late int _epoch = _slot.epoch;
  int _generation = 0;
  bool _closed = false;
  http.Client? _pending;
  static const _changed = ChatIssue('对话已结束或账号已变更，请重新打开助手。');
  void cancel() {
    _generation++;
    _epoch = _slot.epoch;
    _pending?.close();
    _pending = null;
  }

  void close() {
    _closed = true;
    cancel();
  }

  void _check(int current) {
    if (_closed ||
        _epoch != _slot.epoch ||
        current != _generation ||
        revision != IdentityRepository.sessionRevision.value) {
      throw _changed;
    }
  }

  Future<void> _verify(int current) async {
    _check(current);
    if (owner.isEmpty || await repo.diaryOwner() != owner) throw _changed;
    _check(current);
  }

  Future<void> _eligible(int current) async {
    await _verify(current);
    try {
      final result = await repo.authenticated(
        (api, t) => api.chatEligibility(t),
      );
      if (result.owner != owner || !result.eligible) {
        throw const ChatIssue('此账号无法使用外部模型，可继续使用本机功能。');
      }
    } on ApiFailure {
      throw const ChatIssue('无法核对账号，请检查秧秧服务连接。未向模型发送内容。');
    }
    await _verify(current);
  }

  Future<({ChatChoice choice, String secret})?> _read(int current) async {
    await _verify(current);
    if (_needsKey) return null;
    final raw = await _slot.serial(() => ChatVault.storage.read(key: _key));
    await _verify(current);
    if (raw == null) return null;
    final data = jsonDecode(raw) as Map;
    final choice = ChatChoice(data['model'] as String, data['enabled'] as bool);
    final secret = data['key'] as String;
    if (!validModel(choice.model) ||
        !validKey(secret) ||
        data['adultConsent'] != true) {
      throw const ChatIssue('请删除后重新设置密钥。');
    }
    return (choice: choice, secret: secret);
  }

  Future<ChatChoice?> load() async {
    cancel();
    return (await _read(_generation))?.choice;
  }

  Future<void> erase() async {
    cancel();
    final current = _generation;
    // A concurrent save cannot veto a confirmed deletion.
    if (owner.isEmpty ||
        await repo.diaryOwner() != owner ||
        _closed ||
        revision != IdentityRepository.sessionRevision.value ||
        current != _generation) {
      throw _changed;
    }
    await _slot.erase(_key);
  }

  Future<String> _resolve(int current, String model, String replacement) async {
    if (!validModel(model)) throw const ChatIssue('请填写硅基流动模型 ID，无需填写网址。');
    final secret = replacement.isEmpty
        ? (await _read(current))?.secret
        : replacement;
    if (secret == null || !validKey(secret) || model.contains(secret)) {
      throw const ChatIssue('请粘贴完整的硅基流动 API Key，不要包含空格或 Bearer。');
    }
    return secret;
  }

  Future<ChatChoice> configure(
    String model,
    String replacement, {
    required bool adultConsent,
    bool test = false,
  }) async {
    if (!adultConsent) throw const ChatIssue('外部对话仅供成年人使用，请先确认。');
    cancel();
    final current = _generation;
    final secret = await _resolve(current, model, replacement);
    await _eligible(current);
    if (test) {
      await _request(current, model, secret, '请只回复“你好”。', test: true);
    } else {
      await _store(current, model, secret, true);
      _needsKey = false;
    }
    return ChatChoice(model, true);
  }

  Future<void> _store(
    int current,
    String model,
    String secret,
    bool enabled,
  ) async {
    await _verify(current);
    await _slot.serial(() async {
      _check(current);
      final previous = await ChatVault.storage.read(key: _key);
      _check(current);
      _epoch = ++_slot.epoch;
      await ChatVault.storage.write(
        key: _key,
        value: jsonEncode({
          'model': model,
          'key': secret,
          'enabled': enabled,
          'adultConsent': true,
        }),
      );
      try {
        _check(current);
      } on ChatIssue {
        if (previous == null) {
          await ChatVault.storage.delete(key: _key);
        } else {
          await ChatVault.storage.write(key: _key, value: previous);
        }
        rethrow;
      }
    });
  }

  Future<void> disable() async {
    cancel();
    final current = _generation;
    final existing = await _read(current);
    if (existing != null) {
      await _store(current, existing.choice.model, existing.secret, false);
    }
  }

  Future<String> send(String model, String input, {String? quote}) async {
    if (input.trim().isEmpty ||
        input.length > 1000 ||
        sensitiveChat(input) ||
        (quote != null && (quote.length > 8000 || sensitiveChat(quote)))) {
      throw const ChatIssue('请移除敏感资料或过长的引用再发送。');
    }
    cancel();
    final current = _generation;
    final settings = await _read(current);
    if (settings == null ||
        !settings.choice.enabled ||
        settings.choice.model != model) {
      throw const ChatIssue('模型设置有变化，请重新选择。');
    }
    if (input.contains(settings.secret) ||
        (quote?.contains(settings.secret) ?? false)) {
      throw const ChatIssue('聊天里不能发送密钥，请在顶部配置。');
    }
    await _eligible(current);
    return _request(current, model, settings.secret, input, quote: quote);
  }

  Future<String> _request(
    int current,
    String model,
    String secret,
    String text, {
    String? quote,
    bool test = false,
  }) async {
    _check(current);
    final client = createClient();
    _pending = client;
    final request = http.Request('POST', provider.endpoint)
      ..followRedirects = false
      ..headers.addAll({
        'Authorization': 'Bearer $secret',
        'Content-Type': 'application/json; charset=utf-8',
      })
      ..bodyBytes = utf8.encode(
        jsonEncode({
          'model': model,
          'messages': [
            {
              'role': 'user',
              'content': quote == null
                  ? text
                  : '引用之前的回复：\n$quote\n\n本次问题：\n$text',
            },
          ],
          'stream': false,
          'max_tokens': test ? 128 : 1024,
          if (model == provider.recommended) 'enable_thinking': false,
        }),
      );
    try {
      final response = await client
          .send(request)
          .timeout(const Duration(seconds: 45));
      _check(current);
      if (response.statusCode != 200) {
        throw ChatIssue(switch (response.statusCode) {
          401 => 'API Key 无效或已撤销，请在顶部更换。',
          402 => '硅基流动余额不足，请在服务商处检查额度。',
          403 => '请求被拒绝，请核对密钥权限和账号状态。',
          429 => '调用过于频繁或已达限额，请稍后再试。',
          400 || 404 || 422 => '请核对模型 ID、模型权限和消息格式。',
          >= 300 && < 400 => '接口发生跳转，已停止请求，未向新地址发送密钥。',
          _ => '服务商暂时未能完成请求。请先核对用量再决定是否重试。',
        });
      }
      final bytes = <int>[];
      await response.stream
          .forEach((chunk) {
            _check(current);
            if (bytes.length + chunk.length > 256 * 1024) {
              throw const FormatException();
            }
            bytes.addAll(chunk);
          })
          .timeout(const Duration(seconds: 15));
      await _verify(current);
      final result = jsonDecode(utf8.decode(bytes)) as Map;
      final content = result['choices'][0]['message']['content'];
      if (content is! String ||
          content.trim().isEmpty ||
          content.contains(secret) ||
          content.length > 12000) {
        throw const FormatException();
      }
      return content.trim();
    } on ChatIssue {
      rethrow;
    } on TimeoutException {
      throw const ChatIssue('请求超时，可能已计费。未自动重试。');
    } on http.ClientException {
      throw const ChatIssue('无法连接硅基流动，请检查网络。未自动重试。');
    } catch (_) {
      throw const ChatIssue('未收到可显示的回复，请检查服务商用量。未自动重试。');
    } finally {
      client.close();
      if (identical(client, _pending)) _pending = null;
    }
  }
}

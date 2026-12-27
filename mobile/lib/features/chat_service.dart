import 'dart:async';
import 'dart:convert';

import 'package:uuid/uuid.dart';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:http/testing.dart' show MockClient;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import 'package:crypto/crypto.dart';

import '../api/transport.dart';
import '../api/client.g.dart' show CalendarSearch;
import 'expenses.dart' show money, totalNet;
import 'assistant_draft.dart' show taskInstructions;
import 'chat_vault.dart';
import 'identity/data/identity_repository.dart';

export 'chat_vault.dart' show silicon, ChatProvider;

part 'chat_review.dart';

// This client must never inherit family credentials, local QA trust or redirects.

final chatClientFactory = Provider<http.Client Function()>(
  (_) => http.Client.new,
);

const shiftPrompt = '请润色这份成人通用交班模板，只返回简短模板，保留空栏，不补充事实：已完成【】、待处理【】、请接班人确认【】。';

enum _Purpose { normal, shift, memory }

// The model never sees a source, a hit, or the user's free-form query.
enum MemoryActivity {
  run('跑步', ['慢跑', '晨跑', '夜跑', '长跑', '马拉松']),
  read('阅读', ['读书', '书评', '书店', '读后感', '书摘']),
  paint('绘画', ['水彩', '素描', '写生', '画画', '速写']),
  swim('游泳', ['泳池', '蛙泳', '自由泳', '仰泳']),
  hike('徒步', ['登山', '爬山', '远足', '步道']),
  music('练乐器', ['练琴', '钢琴', '吉他', '排练', '演奏']);

  const MemoryActivity(this.topic, this.words);
  final String topic;
  final List<String> words;
  String get prompt =>
      '成人本人活动：$topic。请从${words.join('、')}中选一到三个最有用的往事检索词，只用顿号分隔。';
  List<String> suggestions(String reply) {
    final terms = reply.split('、');
    return terms.length <= 3 &&
            terms.toSet().length == terms.length &&
            terms.every(words.contains)
        ? terms
        : const [];
  }
}

class ChatIssue implements Exception {
  const ChatIssue(this.message);
  final String message;
}

const connectionSample = '请只回复“你好”。';
final _keyMarker = RegExp(r'(^|[^a-z0-9])sk-', caseSensitive: false);
bool resemblesKey(String text) => _keyMarker.hasMatch(text);

bool validModel(String id) =>
    RegExp(r'^[A-Za-z0-9][A-Za-z0-9_.-]*(/[A-Za-z0-9][A-Za-z0-9_.-]*){0,3}$')
        .hasMatch(id) &&
    id.length <= 120 &&
    !resemblesKey(id);

bool validKey(String key) =>
    RegExp(r'^[A-Za-z0-9._~+/=-]{12,512}$').hasMatch(key);

// Best-effort screening of free text, independent of the projection allowlist.
bool sensitiveChat(String text) {
  final compact = text.replaceAll(RegExp(r'[\s\u200b-\u200d\ufeff]'), '');
  // Credentials and identifiers are never exempt, even in a question.
  if (RegExp(
    r'仅在本机|只存本机|仅保存在本机|仅自己可见|本机私密|电子病历|医保卡|确诊书|就医|病症|患病|服用|'
    r'孩子姓名|学校|幼儿园|班级|出生于|小名|[0-9]{1,2}岁|[0-9]{1,3}度[0-9]|'
    r'\d{1,3}[.。]\d{4,}\s*[,，;；/]?[-+]?\d{1,3}[.。]\d{4,}|'
    r'照片|相片|原图|图片|相册|票据原件|data:image|file:|仅限本机|只在本机|本地专用|仅本地|私人日记|'
    r'身份证|護照|护照|学生证|学号|就读|班主任|家庭住址|门牌|经纬|定位|小区|'
    r'病情|就诊|处方|病人|患者|病假|病历|脉搏|血脂|孕周|月经|身高|体重|检验单|检查单|'
    r'passport|passwd|pwd[:=]|latitude|longitude|my(child|son|daughter|diary|blood|health)|'
    r'学生姓名|出生日期|未成年人资料|坐标|定位|地址|住址|我家住|精确位置|经度|纬度|本机专用|仅本机|'
    r'账号|账户|密码|密钥|口令|令牌|验证码|私钥|身份证|token|secret|password|api[-_]?key|'
    r'[\w.+-]+@[\w.-]+|sk-[a-z\d_-]{6,}|bearer[a-z\d._-]{6,}|YY\d{10}|1[3-9]\d{9}|\d{15,18}|'
    r'[-+]?\d{1,3}\.\d{3,}[,，;；/][-+]?\d{1,3}\.\d{3,}',
    caseSensitive: false,
  ).hasMatch(compact)) {
    return true;
  }
  if (!RegExp(
    r'娃|宝贝|小学生|孙子|孙女|未成年|儿童|孩子|宝宝|幼儿|小孩|儿子|女儿|小朋友|日记|健康|发烧|发热|头痛|头疼|确诊|药量|患有|病历|疾病|症状|用药|血压|血糖|体温|诊断|体检|病史|化验|过敏|心率|血氧|服药|住院',
  ).hasMatch(compact)) {
    return false;
  }

  // Only allow a single general question without personal or record markers.
  if (RegExp(r'[\n\r]').hasMatch(text) ||
      !RegExp(r'^[一-鿿]{3,48}[？?。]?$').hasMatch(compact) ||
      RegExp(
        r'我|他|她|本人|个人|私人|家人|自家|咱|姓名|叫|名字|学校|幼儿园|班级|电话|住在|岁|出生|编号|记录|报告|原文|如下|今天|昨天|刚刚|最近|诊断为|确诊|患有|测得|数值|[零〇一二三四五六七八九十百]岁',
      ).hasMatch(compact)) {
    return true;
  }
  return !RegExp(
    r'^(请问|请|能否|可以|能不能)?(如何|怎样|怎么|什么是|为什么|介绍|解释|科普|讲讲|简述|哪些|有哪些)|'
    r'(是什么|有什么用|有哪些|怎么写|怎么做|有哪些方法|要注意什么|有什么好处|有什么区别|有何意义|重要吗)[？?。]?$',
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
      revision = IdentityRepository.sessionRevision.value {
    _epoch = _slot.epoch;
  }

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
    _epoch = _slot.epoch;
    _needsKey = true;
  }
  Future<bool> Function(String)? confirmBudget;
  bool Function() foreground = () => true;
  DateTime Function() clock = DateTime.now;
  bool _needsKey = false;
  final IdentityRepository repo;
  final String owner;
  final int revision;
  final ChatProvider provider;
  final http.Client Function() createClient;
  String get _key => ChatVault.slot(owner, provider);
  late final _slot = ChatVault.access(_key);
  late int _epoch;
  int get settingsVersion => _epoch;
  bool get currentSettings =>
      !_closed && !_slot.stopping && !_slot.unsaved && _epoch == _slot.epoch;
  Completer<void>? _abort;
  int _generation = 0;
  bool _closed = false;
  http.Client? _pending;
  static const _changed = ChatIssue('对话已结束或账号已变更，请重新打开助手。');
  String? _snapshot, _home;
  Map<String, String> _homes = const {};
  Map<String, String> get homes => _homes;
  String get scopeLabel => _homes[_home] ?? '本人';
  Map<String, String> _members = const {};
  Object _conversation = Object();
  ChatReply? _lastReply;
  ChatReply? get lastReply => currentSettings ? _lastReply : null;
  void _clearReplies() {
    _conversation = Object();
    _lastReply = null;
  }

  void switchHome(String? id) {
    _check(_generation);
    if (id != null && !_homes.containsKey(id)) throw _changed;
    cancel();
    IdentityRepository.receiptScope.value++;
    _home = id;
    _clearReplies();
  }

  Future<void> _scope(int current) async {
    _check(current);
    try {
      final spaces = await repo.authenticated((a, t) => a.localFamilies(t));
      final list = await repo.authenticated((a, t) => a.myRosters(t));
      await _verify(current);
      final digest = sha256
          .convert(utf8.encode(jsonEncode([spaces.toJson(), list.toJson()])))
          .toString();
      final names = {for (final h in spaces.items) h.familyId: h.name};
      final members = {for (final h in spaces.items) h.member: h.familyId};
      if (names.length != spaces.items.length ||
          members.length != names.length ||
          members.containsKey('') ||
          list.items.any((h) => !names.containsKey(h.familyId)) ||
          names.containsKey('') ||
          (_snapshot != null && _snapshot != digest)) {
        close();
        throw const ChatIssue('家庭范围已变化，请重新打开助手。');
      }
      _snapshot = digest;
      _members = members;
      _homes = Map.unmodifiable(names);
    } on ChatIssue {
      rethrow;
    } catch (_) {
      throw const ChatIssue('无法核对家庭范围，已停止对话请求。');
    }
  }

  void cancel() {
    _generation++;
    _abort?.complete();
    _abort = null;
    _pending?.close();
    _pending = null;
  }

  void close() {
    _closed = true;
    cancel();
  }

  void _check(int current) {
    if (_closed ||
        !currentSettings ||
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
    _epoch = _slot.epoch;
    cancel();
    final current = _generation;
    final choice = (await _read(current))?.choice;
    _clearReplies();
    if (choice?.enabled == true) {
      try {
        await _eligible(current);
        await _scope(current);
      } on ChatIssue {
        _check(current);
        // Keep local deletion available even without a verifiable family list.
        return ChatChoice(choice!.model, false);
      }
    }
    return choice;
  }

  Future<void> erase() => _stop(remove: true);
  Future<void> disable() => _stop(remove: false);

  // Fence every peer before the first await. Queue the persistent change
  // behind any interrupted write and its rollback, never behind network IO.
  Future<void> _stop({required bool remove}) async {
    if (_closed ||
        owner.isEmpty ||
        revision != IdentityRepository.sessionRevision.value) {
      throw _changed;
    }
    cancel();
    _clearReplies();
    try {
      final saved = await _slot.stop(() async {
        if (await repo.diaryOwner() != owner ||
            revision != IdentityRepository.sessionRevision.value) {
          throw _changed;
        }
        if (remove) {
          await ChatVault.storage.delete(key: _key);
        } else {
          final raw = await ChatVault.storage.read(key: _key);
          if (raw != null) {
            final data = jsonDecode(raw) as Map;
            data['enabled'] = false;
            await ChatVault.storage.write(key: _key, value: jsonEncode(data));
          }
        }
      });
      if (saved != null) _epoch = saved;
    } catch (_) {
      throw const ChatIssue('本次已停止外发，未能保存停用或删除操作。请重试，重启后原设置可能仍有效。');
    }
  }

  Future<String> _resolve(
    int current,
    String model,
    String replacement, {
    required bool test,
  }) async {
    if (!validModel(model)) throw const ChatIssue('请填写硅基流动模型 ID，无需填写网址。');
    final saved = replacement.isEmpty ? await _read(current) : null;
    if (test && saved?.choice.enabled == false) {
      throw const ChatIssue('外部 AI 已关闭，请先保存并使用，再测试留存密钥。');
    }
    final secret = replacement.isEmpty ? saved?.secret : replacement;
    if (secret == null ||
        !validKey(secret) ||
        model.toLowerCase().contains(secret.toLowerCase())) {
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
    _check(_generation);
    if (!adultConsent) throw const ChatIssue('外部对话仅供成年人使用，请先确认。');
    cancel();
    final current = _generation;
    final secret = await _resolve(current, model, replacement, test: test);
    if (test) {
      await _request(current, model, secret, connectionSample, test: true);
    } else {
      await _eligible(current);
      await _scope(current);
      await _store(current, model, secret);
      _needsKey = false;
    }
    _check(current);
    return ChatChoice(model, true);
  }

  Future<void> _store(int current, String model, String secret) async {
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
          'enabled': true,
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

  Future<String> suggestMemoryTerms(
    String model,
    MemoryActivity activity,
    Future<void> Function() recheck,
  ) =>
      _send(model, activity.prompt, purpose: _Purpose.memory, recheck: recheck);

  Future<String> polishShift(String model) =>
      _send(model, shiftPrompt, purpose: _Purpose.shift);

  Future<String> send(
    String model,
    String input, {
    ChatReview? review,
    bool parseTask = false,
    bool shopping = false,
    bool voice = false,
    bool training = false,
    bool automatic = false,
    bool background = false,
  }) => _send(
    model,
    input,
    review: review,
    parseTask: parseTask,
    shopping: shopping,
    voice: voice,
    training: training,
    automatic: automatic,
    background: background,
  );

  Future<String> _send(
    String model,
    String input, {
    ChatReview? review,
    bool parseTask = false,
    bool shopping = false,
    bool voice = false,
    bool training = false,
    bool automatic = false,
    bool background = false,
    Future<void> Function()? recheck,
    _Purpose purpose = _Purpose.normal,
  }) async {
    _check(_generation);
    if (review != null) {
      final used = review._used;
      review._used = true;
      if (used ||
          review._connection != this ||
          review._generation != _generation ||
          review._epoch != _slot.epoch ||
          review._model != model ||
          review._input != input) {
        throw _changed;
      }
    }
    final content = review?.content ?? input;
    if (purpose == _Purpose.shift &&
        (input != shiftPrompt ||
            review != null ||
            parseTask ||
            shopping ||
            voice ||
            training ||
            automatic ||
            background)) {
      throw _changed;
    }
    if (input.trim().isEmpty || input.length > 1000 || sensitiveChat(input)) {
      throw const ChatIssue('请移除敏感资料再发送。');
    }
    cancel();
    final current = _generation;
    final settings = await _read(current);
    if (settings == null ||
        !settings.choice.enabled ||
        settings.choice.model != model) {
      throw const ChatIssue('模型设置有变化，请重新选择。');
    }
    if (content
        .replaceAll(RegExp(r'[\s\u200b-\u200d\ufeff]'), '')
        .contains(settings.secret)) {
      throw const ChatIssue('不能发送密钥。');
    }
    Future<void> validate() async {
      if (review != null) {
        final fresh = await _project(review._source, review._quote);
        if (!fresh.contains(review._data)) {
          throw const ChatIssue('资料或权限已变更，未发送。请重新核对。');
        }
      }
      await _scope(current);
      await recheck?.call();
      _check(current);
    }

    final answer = await _request(
      current,
      model,
      settings.secret,
      content,
      automatic: automatic,
      background: background,
      purpose: purpose,
      shopping: shopping,
      voice: voice,
      training: training,
      parseTask: parseTask,
      source: review?._source,
      validate: validate,
    );
    try {
      await _eligible(current);
      await validate();
    } catch (_) {
      throw const ChatIssue('已发出请求，无法重新核对权限，回复已丢弃。可能计费。');
    }
    _check(current);
    if (purpose != _Purpose.normal) return answer;
    _lastReply = ChatReply._(
      answer,
      _conversation,
      _epoch,
      review?._source == ChatSource.quote ? review!._quote!._origin : review,
    );
    return answer;
  }

  Future<String> _request(
    int current,
    String model,
    String secret,
    String text, {
    bool test = false,
    bool parseTask = false,
    bool automatic = false,
    bool background = false,
    bool shopping = false,
    bool voice = false,
    bool training = false,
    _Purpose purpose = _Purpose.normal,
    ChatSource? source,
    Future<void> Function()? validate,
  }) async {
    _check(current);
    final client = createClient();
    _pending = client;
    final abort = _abort = Completer<void>();
    void interrupt() {
      if (identical(_abort, abort)) cancel();
    }

    _slot.interrupts.add(interrupt);
    Future<T> guarded<T>(Future<T> work) =>
        Future.any([work, abort.future.then<T>((_) => throw _changed)]);
    void release() {
      _slot.interrupts.remove(interrupt);
      if (identical(_abort, abort)) _abort = null;
      if (identical(client, _pending)) {
        client.close();
        _pending = null;
      }
    }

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
            if (parseTask && !test && source == null)
              const {'role': 'system', 'content': taskInstructions},
            {'role': 'user', 'content': text},
          ],
          'stream': false,
          'max_tokens': test ? 128 : 1024,
          if (model == provider.recommended) 'enable_thinking': false,
        }),
      );
    final ledger = UsageLedger(owner);
    final id = const Uuid().v4();
    final usageRevision = ledger.revision;
    var state = '错误';
    Object? usage;
    final budget = MonthlyBudget(owner);
    final epoch = budget.slot.epoch;
    final time = clock();
    late int page;
    var reserved = false;
    try {
      final notice = await budget.reserve(
        id,
        time,
        provider == silicon ? model : '${provider.name}/$model',
        utf8.encode(text).length,
        test ? 128 : 1024,
        automatic: automatic,
        background: background,
      );
      reserved = true;
      _check(current);
      if (notice != null &&
          !(await guarded(
            confirmBudget?.call(notice) ?? Future.value(false),
          ))) {
        throw const BudgetStop('已取消，未发送。');
      }
      _check(current);
      page = await ledger.start(
        id,
        time,
        provider,
        model,
        test
            ? '固定问候'
            : purpose == _Purpose.memory
            ? '成人本人活动检索词'
            : purpose == _Purpose.shift
            ? '成人通用交班模板'
            : training
            ? '成人训练需求'
            : voice
            ? "成人通用事项"
            : shopping
            ? '成人购物清单'
            : source == null
            ? '本次问题'
            : '本次问题 + ${source.label}',
        test
            ? '本人测试连接'
            : purpose == _Purpose.normal &&
                  !voice &&
                  !shopping &&
                  !training &&
                  source == null
            ? '本人点击发送'
            : '本人逐次确认',
      );
    } catch (e) {
      release();
      if (reserved) await budget.settle(id, time, false, null);
      if (e is BudgetStop) throw ChatIssue(e.message);
      if (e is ChatIssue) rethrow;
      throw const ChatIssue('无法保存用量记录，未发送。');
    }
    var sent = false;
    try {
      await guarded(_eligible(current));
      await guarded(validate?.call() ?? _scope(current));
      // Drain policy edits and receipts queued while checking authority.
      await budget.slot.serial(() async {});
      _check(current);
      if (usageRevision != ledger.revision) throw _changed;
      if (!foreground() ||
          epoch != budget.slot.epoch ||
          MonthlyBudget.month(time) != MonthlyBudget.month(clock())) {
        throw const ChatIssue('月份或预算已变更，请重新核对。');
      }
      _check(current);
      sent = true;
      final response = await guarded(
        client.send(request).timeout(const Duration(seconds: 45)),
      );
      _check(current);
      if (response.statusCode == 408 || response.statusCode == 504) {
        throw TimeoutException('provider');
      }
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
      await guarded(
        response.stream
            .forEach((chunk) {
              _check(current);
              if (bytes.length + chunk.length > 256 * 1024) {
                throw const FormatException();
              }
              bytes.addAll(chunk);
            })
            .timeout(const Duration(seconds: 15)),
      );
      await _verify(current);
      final result = jsonDecode(utf8.decode(bytes)) as Map;
      usage = result['usage'];
      final content = result['choices'][0]['message']['content'];
      if (content is! String ||
          content.trim().isEmpty ||
          content.toLowerCase().contains(secret.toLowerCase()) ||
          resemblesKey(content) ||
          content.length > 12000) {
        throw const FormatException();
      }
      state = '成功';
      return content.trim();
    } on ChatIssue {
      rethrow;
    } on TimeoutException {
      state = '超时 · 费用待核对';
      throw const ChatIssue('请求超时，可能已计费。未自动重试。');
    } on http.ClientException {
      throw const ChatIssue('无法连接硅基流动，请检查网络。未自动重试。');
    } catch (_) {
      throw const ChatIssue('未收到可显示的回复，请检查服务商用量。未自动重试。');
    } finally {
      if (sent && abort.isCompleted) {
        state = "已停止 · 费用未知";
        usage = null;
      }
      release();
      try {
        await budget.settle(id, time, sent, usage);
        await ledger.finish(page, id, sent ? state : null, usage);
      } catch (_) {
        if (!sent) throw const ChatIssue('未发送，记录清理失败。');
        throw const ChatIssue('请求已发出，用量记录失败，请核对服务商账单。');
      }
    }
  }
}

import '../../play_book.dart';
import '../../object_book.dart';
import '../../food_batch.dart';
import '../../group_purchase.dart';
import '../../shortlist.dart';
import '../../goal.dart';
import '../../habit_values.dart';
import '../../exercise_review.dart';
import '../../week_book.dart';
import '../../health_log.dart';
import '../../preparation_record.dart';

import 'package:flutter/widgets.dart' show StringCharacters;

import '../../plan.dart';
import '../../diary_store.dart'
    show pruneVideos, freeSlot, trainingSlot, careOrder, readCareOrder;

import 'dart:convert';

import '../../ledger.dart';

import 'dart:io' show Platform;

import 'package:flutter/services.dart' show MethodChannel;

import 'package:uuid/uuid.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../../../api/client.g.dart';
import '../../../api/transport.dart';
import '../../chat_vault.dart';
import 'local_profile.dart';

typedef CheckCalendar = ({List<String> times, bool remind, String version});

bool checkTomorrow(List<String> times, DateTime today) {
  final tomorrow = DateTime(
    today.year,
    today.month,
    today.day + 1,
  ).toString().substring(0, 10);
  return times.any(
    (time) => time.startsWith('$tomorrow ') && checkMinute(time) != null,
  );
}

DateTime? checkMinute(String text) {
  final time = DateTime.tryParse(text);
  return time != null && !time.isUtc && time.toString().substring(0, 16) == text
      ? time
      : null;
}

final identityProvider = Provider.autoDispose<IdentityRepository>((ref) {
  final transport = Transport();
  ref.onDispose(transport.close);
  return IdentityRepository(
    ApiClient(transport),
    const FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    ),
  );
});

typedef BabyLetter = ({String body, String date, String? target});

class FirstMoment {
  const FirstMoment(this.day, this.title, this.marked);
  final String day, title;
  final bool marked;
  FirstMoment get toggle => FirstMoment(day, title, !marked);
  void validate() {
    final date = DateTime.tryParse(day);
    if (date == null ||
        date.year < 1 ||
        date.isAfter(DateTime.now()) ||
        date.toIso8601String().split('T').first != day ||
        title.trim().isEmpty ||
        title.trim() != title ||
        title.characters.length > 80) {
      throw const FormatException('请填写 1 至 80 字和有效日期，最晚为今天');
    }
  }
}

typedef LetterChild = ({
  String storyRef,
  String target,
  String label,
  int version,
});

extension StoryScope on LetterChild {
  // The permanent subject and the current authorization are independent.
  String get storySlot => '$storyRef/${target.split('/').last}';
}

enum HomeEntry { reading, feeding }

typedef CustomEvent = ({String name, DateTime time});
typedef CustomAppend = ({String name, bool create, int version});

typedef PersonalLinks = ({bool mood, bool anniversary, int version});
typedef HomeChoice = ({HomeEntry? entry, bool hidden, int version});

enum PersonalStage { off, preparing, pregnant, period, recovery }

// Local civil dates. Empty end means unknown, never an inferred range.
typedef PeriodDates = (String, String);

class PeriodInputError extends FormatException {
  const PeriodInputError(super.message);
}

enum TimerKind {
  movement('胎动'),
  contraction('宫缩');

  const TimerKind(this.label);
  final String label;
}

// A fixed display offset keeps saved wall times unambiguous across travel and DST.
String timerStamp(DateTime instant) => instant
    .toUtc()
    .add(const Duration(hours: 8))
    .toIso8601String()
    .substring(0, 19)
    .replaceFirst('T', ' ');

void _validateTimes(List<PeriodDates> rows, {Set<PeriodDates>? existing}) {
  final now = timerStamp(DateTime.now());
  rows.sort((a, b) => b.$1.compareTo(a.$1));
  String? next;
  for (final row in rows) {
    final (start, end) = row;
    for (final value in [start, if (end.isNotEmpty) end]) {
      final parsed = DateTime.tryParse('${value}Z');
      if (value.length != 19 ||
          parsed == null ||
          value.startsWith('0000') ||
          parsed.toIso8601String().substring(0, 19).replaceFirst('T', ' ') !=
              value ||
          (existing != null &&
              !existing.contains(row) &&
              value.compareTo(now) > 0)) {
        throw const PeriodInputError('请核对设备时钟，按 YYYY-MM-DD HH:mm:ss 填写已发生的时间');
      }
    }
    if (end.isNotEmpty && end.compareTo(start) <= 0) {
      throw const PeriodInputError('结束须晚于开始，请核对时钟或更正时间');
    }
    if (next != null && (end.isEmpty || end.compareTo(next) > 0)) {
      throw const PeriodInputError('同类计时不能重叠，请核对记录');
    }
    next = start;
  }
}

void _validatePeriods(List<PeriodDates> rows, {Set<PeriodDates>? existing}) {
  final today = DateTime.now().toIso8601String().substring(0, 10);
  void check(String day, bool changed) {
    final date = DateTime.tryParse('${day}T00:00:00Z');
    if (day.length != 10 ||
        day.startsWith('0000') ||
        date == null ||
        date.toIso8601String().substring(0, 10) != day ||
        (changed && day.compareTo(today) > 0)) {
      throw const PeriodInputError('请用 YYYY-MM-DD 填写已发生的真实日期');
    }
  }

  rows.sort((a, b) => b.$1.compareTo(a.$1));
  String? next;
  for (final (start, end) in rows) {
    final changed = existing != null && !existing.contains((start, end));
    check(start, changed);
    if (end.isNotEmpty) check(end, changed);
    if (end.isNotEmpty && end.compareTo(start) < 0) {
      throw const PeriodInputError('结束日不能早于开始日');
    }
    if (next != null && (end.isEmpty ? start : end).compareTo(next) >= 0) {
      throw const PeriodInputError('日期重复或重叠，请核对已有记录');
    }
    next = start;
  }
}

typedef CycleLog = ({String raw, Map<String, List<String>> days, bool predict});

class IdentityRepository {
  Future<bool> hideForecast(String owner, {bool? value}) async {
    final key = "$_scope.hideForecast.$owner";
    if (value != null) await _store.write(key: key, value: value.toString());
    return await _store.read(key: key) == "true";
  }

  IdentityRepository(
    this._api,
    this._store, {
    DateTime Function()? eventClock,
    DateTime Function()? sleepClock,
  }) : sleepNow = sleepClock ?? DateTime.now,
       _eventClock = eventClock ?? DateTime.now;
  final DateTime Function() _eventClock, sleepNow;

  final ApiClient _api;
  Future<String> noteQueueKey(String family) async {
    final token = await _store.read(key: sessionKey);
    if (token == null) throw const ApiFailure('session_changed');
    return '$_scope.notes.${sha256.convert(utf8.encode("$token/$family"))}';
  }

  Future<NoteEdit?> pendingNote(String key) async {
    final value = await _store.read(key: key);
    return value == null
        ? null
        : NoteEdit.fromJson(jsonDecode(value) as Map<String, dynamic>);
  }

  Future<void> queueNote(String key, NoteEdit? note) => _change(() async {
    if (note == null) {
      await _store.delete(key: key);
      return;
    }
    if (await noteQueueKey(note.family) != key) {
      throw const ApiFailure('session_changed');
    }
    // Index first so a failed write never leaves an undiscoverable draft.
    final keys = await _noteKeys();
    if (keys.add(key)) {
      await _store.write(key: _noteIndex, value: jsonEncode(keys.toList()));
    }
    await _store.write(key: key, value: jsonEncode(note.toJson()));
  });

  static String get _noteIndex => '$_scope.noteIndex';
  Future<Set<String>> _noteKeys() async {
    final value = await _store.read(key: _noteIndex);
    if (value == null) return {};
    return (jsonDecode(value) as List)
        .cast<String>()
        .where((k) => k.startsWith('$_scope.notes.'))
        .toSet();
  }

  Future<void> _clearNotes() async {
    final keys = await _noteKeys();
    for (final key in keys) {
      await _store.delete(key: key);
    }
    if (keys.isNotEmpty) await _store.delete(key: _noteIndex);
  }

  final FlutterSecureStorage _store;

  Future<ExitBatch> exitBatch(
    String owner,
    int revision,
    String section, {
    String stamp = '',
    String item = '',
  }) async {
    await _verifyOwner(owner, revision);
    final result = await authenticated(
      (api, t) => api.serviceExit(
        ExitQuery(section: section, stamp: stamp, item: item),
        t,
      ),
    );
    await _verifyOwner(owner, revision);
    if (result.owner != owner || (stamp.isNotEmpty && result.stamp != stamp)) {
      throw StateError('changed');
    }
    return result;
  }

  static Future<void> _exitTail = Future.value();

  Future<String> exitPart(
    ExitBatch plan,
    String section,
    ExitEntry entry,
    int revision,
  ) {
    final work = _exitTail.then(
      (_) => _readExitPart(plan, section, entry, revision),
    );
    _exitTail = work.then<void>((_) {}, onError: (Object _) {});
    return work;
  }

  Future<String> _readExitPart(
    ExitBatch plan,
    String section,
    ExitEntry entry,
    int revision,
  ) async {
    final owner = plan.owner;
    final key =
        '$_scope.serviceExit.$owner.$section.${plan.stamp}.${entry.item}';
    bool valid(String? data) =>
        data != null &&
        utf8.encode(data).length == entry.size &&
        sha256.convert(utf8.encode(data)).toString() == entry.checksum;
    await _verifyOwner(owner, revision);
    var value = await _store.read(key: key);
    if (valid(value)) {
      // A cached file alone cannot establish a live grant.
      await exitBatch(owner, revision, section, stamp: plan.stamp);
    } else {
      final batch = await exitBatch(
        owner,
        revision,
        section,
        stamp: plan.stamp,
        item: entry.item,
      );
      if (!valid(batch.body)) throw StateError('corrupt');
      await _store.write(key: key, value: batch.body);
      value = await _store.read(key: key);
    }
    await _verifyOwner(owner, revision);
    if (!valid(value)) throw StateError('corrupt');
    return value!;
  }

  Future<void> exportRisk(
    MigrationView plan,
    int revision,
    void Function(int) progress, {
    required bool download,
  }) async {
    await _verifyOwner(plan.owner, revision);
    var count = 0;
    for (final file in plan.files) {
      final key = '$_scope.exit.${plan.owner}.${file.sample}.${file.checksum}';
      bool matches(String? text) =>
          text != null &&
          sha256.convert(utf8.encode(text)).toString() == file.checksum;
      if (!matches(await _store.read(key: key))) {
        if (!download) continue;
        final copy = await authenticated((api, t) {
          if (sessionRevision.value != revision) throw StateError('会话已变化');
          return api.exportSample(QuotaSample(sample: file.sample), t);
        });
        await _verifyOwner(plan.owner, revision);
        if (!matches(copy.content)) throw StateError('清单已变化');
        await _store.write(key: key, value: copy.content);
        if (!matches(await _store.read(key: key))) throw StateError('无法读回');
      }
      await _verifyOwner(plan.owner, revision);
      progress(++count);
    }
  }

  Future<int> migrateForExit(ExitPlan plan, int revision) async {
    void guard() {
      if (sessionRevision.value != revision) throw StateError('会话已变化');
    }

    await _verifyOwner(plan.owner, revision);
    final bytes = utf8.encode(plan.stamp).toList();
    for (final file in plan.files) {
      guard();
      final copy = await authenticated((api, t) {
        guard();
        return api.exportSample(QuotaSample(sample: file.sample), t);
      });
      guard();
      final key = '$_scope.exit.${plan.owner}.${file.sample}.${file.checksum}';
      if (sha256.convert(utf8.encode(copy.content)).toString() !=
          file.checksum) {
        throw StateError('文件已变化');
      }
      await _store.write(key: key, value: copy.content);
      final read = await _store.read(key: key);
      guard();
      if (read != copy.content) throw StateError('无法读回');
      bytes.addAll(utf8.encode(read!));
    }
    return int.parse(
          sha256.convert(bytes).toString().substring(0, 15),
          radix: 16,
        ) +
        1;
  }

  Future<Map<String, String>> exitCopies() async {
    final revision = sessionRevision.value;
    final owner = await diaryOwner();
    if (owner == null) throw const ApiFailure('session_changed');
    final prefix = '$_scope.exit.$owner.';
    final result = <String, String>{};
    for (final entry in (await _store.readAll()).entries) {
      if (!entry.key.startsWith(prefix)) continue;
      final parts = entry.key.substring(prefix.length).split('.');
      if (parts.length != 2 ||
          sha256.convert(utf8.encode(entry.value)).toString() != parts.last) {
        throw StateError('本机副本校验失败');
      }
      result['样本 #${parts.first} · ${parts.last.substring(0, 12)}'] =
          entry.value;
    }
    await _verifyOwner(owner, revision);
    return result;
  }

  // Shared totals have no dependency on the private ledger or its journal.
  Future<
    ({
      int target,
      int total,
      bool manager,
      bool shared,
      bool contribute,
      String version,
    })?
  >
  savingsProgress(
    String owner,
    String peer, {
    String action = '读取',
    int cents = 0,
    String version = '',
  }) async {
    final rev = sessionRevision.value;
    ({
      int target,
      int total,
      bool manager,
      bool shared,
      bool contribute,
      String version,
    })?
    result;
    await _change(() async {
      final families = await authenticatedOwner(
        owner,
        (api, t) => api.myFamilies(t),
      );
      final family = families.items.singleWhere((f) {
        final ids = f.members.map((m) => m.profile.yangyangId).toSet();
        return owner != peer && ids.contains(owner) && ids.contains(peer);
      });
      final pair = [owner, peer]..sort();
      final scope = jsonEncode([family.familyId, family.rosterVersion, pair]);
      final key =
          '$_scope.savingPair.${pair.map((id) => sha256.convert(utf8.encode(id))).join(".")}.${sha256.convert(utf8.encode(scope))}';
      String stamp(int n) =>
          n == 0 ? '' : sha256.convert(utf8.encode('$key/$n')).toString();
      final raw = await _store.read(key: key);
      final state = raw == null
          ? <String, dynamic>{
              'manager': owner,
              'target': 0,
              'total': 0,
              'version': 0,
              'shared': false,
            }
          : jsonDecode(raw) as Map<String, dynamic>;
      final manager = state['manager'] == owner;
      final current = state['version'] as int;
      if (!manager && state['shared'] != true ||
          raw == null && action != '设目标') {
        if (action == '读取') return;
        throw StateError('未授权');
      }
      if (action != '读取') {
        if (version != stamp(current)) throw StateError('请重新核对进度');
        if (action == '贡献' || action == '设目标') {
          if (cents <= 0 || cents > 9999999999) throw StateError('请核对金额');
        }
        switch (action) {
          case '贡献' when manager || state['contribute'] == true:
            if (state['total'] + cents > state['target']) {
              throw StateError('超过目标');
            }
            state['total'] += cents;
          case '设目标' when manager && cents >= state['total']:
            state['target'] = cents;
          case '允许贡献' when manager:
          case '授权进度' when manager:
          case '撤权' when manager:
            state['shared'] = action != '撤权';
            state['contribute'] = action == '允许贡献';
          default:
            throw StateError('请核对权限与目标');
        }
        state['version'] = current + 1;
        await _verifyOwner(owner, rev);
        await _store.write(key: key, value: jsonEncode(state));
      }
      await _verifyOwner(owner, rev);
      result = (
        target: state['target'] as int,
        total: state['total'] as int,
        manager: manager,
        shared: state['shared'] as bool,
        contribute: state['contribute'] == true,
        version: stamp(state['version'] as int),
      );
    });
    await _verifyOwner(owner, rev);
    return result;
  }

  Future<Ledger> ledger(String owner, [Posting? entry]) async {
    final revision = sessionRevision.value;
    late Ledger result;
    await _change(() async {
      await _verifyOwner(owner, revision);
      final key = '$_scope.ledger.v1.$owner';
      result = Ledger(await _store.read(key: key));
      // Journal one confirmed intent before replacing the immutable event list.
      final journal = '$key.pending';
      Future<void> barrier() async {
        try {
          await _flushLocal();
        } on StateError {
          throw Exception('流水持久化未确认');
        }
      }

      Future<void> apply(Posting row, {required bool recovering}) async {
        if (row.kind == '纠错' && row.fields.first != owner) {
          throw StateError('请核对操作者');
        }
        final before = {for (final r in result.purchaseExpenses) r.id: r.cents};
        result.post(row, recovering: recovering);
        for (final r in result.purchaseExpenses) {
          if (before[r.id] == r.cents) before.remove(r.id);
        }
        // Invalidate before committing the new ledger, including journal replay.
        for (final id in before.keys) {
          await _store.delete(key: _groupKey(owner, purchaseCode(id)));
        }
        if (before.isNotEmpty) await barrier();
        if (!recovering) {
          await _store.write(key: journal, value: jsonEncode(row));
        }
        await barrier();
        await _verifyOwner(owner, revision);
        await _store.write(key: key, value: result.encode());
        await barrier();
        await _store.delete(key: journal);
        await barrier();
      }

      final previous = await _store.read(key: journal);
      if (previous != null) {
        await apply(Posting.read(jsonDecode(previous)), recovering: true);
      }
      if (entry != null) {
        await apply(entry, recovering: false);
      }
      await _verifyOwner(owner, revision);
    });
    return result;
  }

  Future<bool> amountsHidden(String owner) async {
    final revision = sessionRevision.value;
    final value = await _store.read(key: '$_scope.hideAmounts.$owner');
    await _verifyOwner(owner, revision);
    return value != null;
  }

  Future<void> hideAmounts(String owner, bool hide) {
    final revision = sessionRevision.value;
    return _change(() async {
      await _verifyOwner(owner, revision);
      await _store.write(
        key: '$_scope.hideAmounts.$owner',
        value: hide ? '1' : null,
      );
    });
  }

  Future<void> shareExpense(String owner, ShareExpense request) {
    final revision = sessionRevision.value;
    return _change(() async {
      await _verifyOwner(owner, revision);
      await authenticated((api, token) => api.shareExpense(request, token));
    });
  }

  Future<BudgetAction?> pendingBudget(String owner) async {
    final revision = sessionRevision.value;
    final raw = await _store.read(key: '$_scope.budget.$owner');
    await _verifyOwner(owner, revision);
    return raw == null
        ? null
        : BudgetAction.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  }

  Future<BudgetView> saveBudget(String owner, BudgetAction row) async {
    late BudgetView result;
    await _change(() async {
      final pending = await pendingBudget(owner);
      if (await pendingExpense(owner) != null ||
          await pendingSettlement(owner) != null ||
          await pendingSplit(owner) != null ||
          await pendingReview(owner) != null ||
          await pendingRefund(owner) != null ||
          (pending != null && pending.operation != row.operation)) {
        throw const ApiFailure('expense_pending');
      }
      final key = '$_scope.budget.$owner';
      if (pending == null) {
        await _store.write(key: key, value: jsonEncode(row.toJson()));
      }
      try {
        result = await authenticated(
          (api, token) => api.categoryBudget(pending ?? row, token),
        );
      } on ApiFailure catch (e) {
        if (e.code == 'invalid_input' ||
            e.code == 'expense_unavailable' ||
            e.code == 'expense_changed') {
          await _store.delete(key: key);
        }
        rethrow;
      }
      await _store.delete(key: key);
    });
    return result;
  }

  Future<ExpenseInput?> pendingExpense(String owner) async {
    final revision = sessionRevision.value;
    final raw = await _store.read(key: '$_scope.expense.$owner');
    await _verifyOwner(owner, revision);
    return raw == null
        ? null
        : ExpenseInput.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  }

  Future<void> saveExpense(String owner, ExpenseInput row) => _change(() async {
    final pending = await pendingExpense(owner);
    if (await pendingBudget(owner) != null) {
      throw const ApiFailure("expense_pending");
    }
    if (await pendingSettlement(owner) != null ||
        await pendingSplit(owner) != null ||
        await pendingReview(owner) != null ||
        await pendingRefund(owner) != null ||
        (pending != null && pending.operation != row.operation)) {
      throw const ApiFailure('expense_pending');
    }
    final key = '$_scope.expense.$owner';
    if (pending == null) {
      await _store.write(key: key, value: jsonEncode(row.toJson()));
    }
    try {
      await authenticated(
        (api, token) => api.recordExpense(pending ?? row, token),
      );
    } on ApiFailure catch (e) {
      if (e.code == 'invalid_input' ||
          e.code == 'expense_unavailable' ||
          e.code == 'expense_changed') {
        await _store.delete(key: key);
      }
      rethrow;
    }
    await _store.delete(key: key);
  });

  Future<RefundInput?> pendingRefund(String owner) async {
    final revision = sessionRevision.value;
    final raw = await _store.read(key: '$_scope.refund.$owner');
    await _verifyOwner(owner, revision);
    return raw == null
        ? null
        : RefundInput.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  }

  Future<void> saveRefund(String owner, RefundInput row) => _change(() async {
    final pending = await pendingRefund(owner);
    if (await pendingSettlement(owner) != null ||
        await pendingSplit(owner) != null ||
        await pendingReview(owner) != null ||
        await pendingBudget(owner) != null ||
        await pendingExpense(owner) != null ||
        (pending != null && pending.operation != row.operation)) {
      throw const ApiFailure('expense_pending');
    }
    final key = '$_scope.refund.$owner';
    if (pending == null) {
      await _store.write(key: key, value: jsonEncode(row.toJson()));
    }
    try {
      await authenticated(
        (api, token) => api.recordRefund(pending ?? row, token),
      );
    } on ApiFailure catch (e) {
      if (e.code == 'refund_exceeded' ||
          e.code == 'invalid_input' ||
          e.code == 'expense_unavailable' ||
          e.code == 'expense_changed') {
        await _store.delete(key: key);
      }
      rethrow;
    }
    await _store.delete(key: key);
  });

  Future<ReviewInput?> pendingReview(String owner) async {
    final revision = sessionRevision.value;
    final raw = await _store.read(key: '$_scope.review.$owner');
    await _verifyOwner(owner, revision);
    return raw == null
        ? null
        : ReviewInput.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  }

  Future<void> saveReview(String owner, ReviewInput row) => _change(() async {
    final pending = await pendingReview(owner);
    if (await pendingSettlement(owner) != null ||
        await pendingSplit(owner) != null ||
        await pendingRefund(owner) != null ||
        await pendingBudget(owner) != null ||
        await pendingExpense(owner) != null ||
        (pending != null && pending.operation != row.operation)) {
      throw const ApiFailure('expense_pending');
    }
    final key = '$_scope.review.$owner';
    if (pending == null) {
      await _store.write(key: key, value: jsonEncode(row.toJson()));
    }
    try {
      await authenticated(
        (api, token) => api.recordReview(pending ?? row, token),
      );
    } on ApiFailure catch (e) {
      if (e.code == 'refund_exceeded' ||
          e.code == 'invalid_input' ||
          e.code == 'expense_unavailable' ||
          e.code == 'expense_changed') {
        await _store.delete(key: key);
      }
      rethrow;
    }
    await _store.delete(key: key);
  });

  Future<SplitInput?> pendingSplit(String owner) async {
    final revision = sessionRevision.value;
    final raw = await _store.read(key: '$_scope.split.$owner');
    await _verifyOwner(owner, revision);
    return raw == null
        ? null
        : SplitInput.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  }

  Future<void> saveSplit(String owner, SplitInput row) => _change(() async {
    final pending = await pendingSplit(owner);
    if (await pendingSettlement(owner) != null ||
        await pendingReview(owner) != null ||
        await pendingRefund(owner) != null ||
        await pendingBudget(owner) != null ||
        await pendingExpense(owner) != null ||
        (pending != null && pending.operation != row.operation)) {
      throw const ApiFailure('expense_pending');
    }
    final key = '$_scope.split.$owner';
    if (pending == null) {
      await _store.write(key: key, value: jsonEncode(row.toJson()));
    }
    try {
      await authenticated(
        (api, token) => api.recordSplit(pending ?? row, token),
      );
    } on ApiFailure catch (e) {
      if (e.code == 'refund_exceeded' ||
          e.code == 'invalid_input' ||
          e.code == 'expense_unavailable' ||
          e.code == 'expense_changed') {
        await _store.delete(key: key);
      }
      rethrow;
    }
    await _store.delete(key: key);
  });

  Future<SettlementInput?> pendingSettlement(String owner) async {
    final revision = sessionRevision.value;
    final raw = await _store.read(key: '$_scope.settlement.$owner');
    await _verifyOwner(owner, revision);
    return raw == null
        ? null
        : SettlementInput.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  }

  Future<void> saveSettlement(String owner, SettlementInput row) =>
      _change(() async {
        final pending = await pendingSettlement(owner);
        if (await pendingSplit(owner) != null ||
            await pendingReview(owner) != null ||
            await pendingRefund(owner) != null ||
            await pendingBudget(owner) != null ||
            await pendingExpense(owner) != null ||
            (pending != null && pending.operation != row.operation)) {
          throw const ApiFailure('expense_pending');
        }
        final key = '$_scope.settlement.$owner';
        if (pending == null) {
          await _store.write(key: key, value: jsonEncode(row.toJson()));
        }
        try {
          await authenticated(
            (api, token) => api.recordSettlement(pending ?? row, token),
          );
        } on ApiFailure catch (e) {
          if (e.code == 'refund_exceeded' ||
              e.code == 'invalid_input' ||
              e.code == 'expense_unavailable' ||
              e.code == 'expense_changed') {
            await _store.delete(key: key);
          }
          rethrow;
        }
        await _store.delete(key: key);
      });

  Future<String?> pendingOperation(String member) =>
      _store.read(key: '$_scope.plan.$member');
  Future<void> planMarker(String member, String? operation) =>
      _store.write(key: '$_scope.plan.$member', value: operation);
  Future<String?> conflictPreference(String member) =>
      _store.read(key: "$_scope.conflict.$member");
  Future<void> setConflictPreference(String member, String value) =>
      _store.write(key: "$_scope.conflict.$member", value: value);
  Future<void> _flushLocal() async {
    if (Platform.isAndroid &&
        await const MethodChannel('yangyang/plan-storage')
                .invokeMethod<bool>('flush') !=
            true) {
      throw StateError('保存未核实，请重新打开');
    }
  }

  static final receiptScope = ValueNotifier(0);

  Future<List<Map<String, dynamic>>> receipts(
    String owner,
    int revision,
    int scope, {
    String? remove,
    String? operation,
    String? merchant,
    int? cents,
  }) async {
    late List<Map<String, dynamic>> rows;
    Future<void> verify() async {
      await _verifyOwner(owner, revision);
      if (scope != receiptScope.value) {
        throw const ApiFailure('session_changed');
      }
    }

    await _change(() async {
      await verify();
      final key = '${_localKey(owner)}.receipts';
      final raw = await _store.read(key: key);
      rows = (jsonDecode(raw ?? '[]') as List)
          .cast<Map<String, dynamic>>()
          .toList();
      if (remove != null && operation != null) throw const FormatException();
      final existing = rows.where((r) => r['id'] == operation);
      if (operation != null &&
          existing.isNotEmpty &&
          (existing.single['merchant'] != merchant?.trim() ||
              existing.single['cents'] != cents)) {
        throw StateError('原操作已入账，请重新核对');
      }
      if (remove != null) rows.removeWhere((r) => r['id'] == remove);
      if (operation != null && existing.isEmpty) {
        if (operation.isEmpty ||
            merchant == null ||
            merchant.trim().isEmpty ||
            merchant.runes.length > 48 ||
            merchant.contains(RegExp(r'[\r\n\x00]')) ||
            cents == null ||
            cents <= 0 ||
            cents > 9999999999) {
          throw const FormatException();
        }
        rows.insert(0, {
          'id': operation,
          'merchant': merchant.trim(),
          'cents': cents,
          'date': DateTime.now().toIso8601String(),
        });
      }
      if (operation != null || remove != null) {
        await verify();
        final encoded = jsonEncode(rows);
        await _store.write(key: key, value: encoded);
        await _flushLocal();
        if (await _store.read(key: key) != encoded) throw StateError('写入未核实');
      }
      await verify();
    });
    return rows;
  }

  static final sessionRevision = ValueNotifier(0);
  // Do not restore SMS-era sessions or send another service's bearer token.
  static final _scope =
      'yangyang.password.${sha256.convert(utf8.encode(Transport.origin))}';
  static final sessionKey = '$_scope.session';
  static final bindingKey = '$_scope.diaryOwner';
  Future<void> _bind(String token, Profile profile) => _store.write(
    key: bindingKey,
    value: '${sha256.convert(utf8.encode(token))}:${profile.yangyangId}',
  );
  Future<String?> diaryOwner() async {
    final revision = sessionRevision.value;
    final token = await _store.read(key: sessionKey);
    if (token == null) return null;
    final prefix = '${sha256.convert(utf8.encode(token))}:';
    final binding = await _store.read(key: bindingKey);
    if (revision != sessionRevision.value ||
        binding == null ||
        !binding.startsWith(prefix)) {
      return null;
    }
    return binding.substring(prefix.length);
  }

  String _dayPrefix(String owner) =>
      '$_scope.privateDay.${sha256.convert(utf8.encode(owner))}.';

  Future<List<Goal>> personalGoals(
    String owner,
    int revision,
    int scope, {
    List<Goal>? previous,
    List<Goal>? save,
  }) async {
    void check() {
      if (revision != sessionRevision.value || scope != receiptScope.value) {
        throw StateError('视角已变化');
      }
    }

    check();
    final mode = await authenticatedOwner(
      owner,
      (api, token) => api.myAgeMode(token),
    );
    if (mode.owner != owner ||
        !{'school', 'teen', 'ordinary'}.contains(mode.mode)) {
      throw const ApiFailure('sign_in_required');
    }
    final key = '${_dayPrefix(owner)}goals.v1';
    late List<Goal> result;
    await _change(() async {
      await _verifyOwner(owner, revision);
      check();
      final raw = await _store.read(key: key) ?? '[]';
      result = (jsonDecode(raw) as List)
          .cast<Map<String, dynamic>>()
          .map(Goal.fromJson)
          .toList();
      if (save == null && result.any((g) => g.id.isEmpty)) {
        result = result.map((g) => g.identified()).toList();
        await _verifyOwner(owner, revision);
        check();
        await _store.write(key: key, value: jsonEncode(result));
      }
      if (save != null) {
        if (jsonEncode(previous) != raw) throw StateError('目标已变化');
        await _verifyOwner(owner, revision);
        check();
        await _store.write(key: key, value: jsonEncode(save));
        result = save;
      }
      await _verifyOwner(owner, revision);
      check();
    });
    return result;
  }

  Future<Map<String, String>> privateDay(
    String owner,
    String day, {
    String? field,
    String? value,
  }) async {
    final revision = sessionRevision.value;
    final mode = await authenticatedOwner(
      owner,
      (api, token) => api.myAgeMode(token),
    );
    if (mode.owner != owner ||
        !{'school', 'teen', 'ordinary'}.contains(mode.mode)) {
      throw const ApiFailure('sign_in_required');
    }
    final key = '${_dayPrefix(owner)}$day';
    late Map<String, String> data;
    await _change(() async {
      await _verifyOwner(owner, revision);
      final raw = await _store.read(key: key);
      data = raw == null
          ? <String, String>{}
          : Map<String, String>.from(jsonDecode(raw) as Map);
      await _verifyOwner(owner, revision);
      if (field != null && value != null) {
        data = habitValues(data, field, value);
        await _store.write(key: key, value: jsonEncode(data));
        await _verifyOwner(owner, revision);
      }
    });
    return data;
  }

  Future<PersonalStage> personalStage(
    String owner,
    int revision, {
    PersonalStage? select,
  }) async {
    final scope = receiptScope.value;
    var result = PersonalStage.off;
    await _change(() async {
      await _verifyOwner(owner, revision);
      if (scope != receiptScope.value) {
        throw const ApiFailure('session_changed');
      }
      final key = '${_localKey(owner)}.entry';
      if (select == null) {
        final value = await _store.read(key: key);
        result = PersonalStage.values.firstWhere(
          (item) => item.name == value,
          orElse: () => PersonalStage.off,
        );
      } else {
        if (select != PersonalStage.period) {
          await _savePrompt(owner, null);
          await _clearForecast(owner);
          await _verifyOwner(owner, revision);
          if (scope != receiptScope.value) {
            throw const ApiFailure('session_changed');
          }
        }
        if (select != PersonalStage.pregnant) {
          // Rotate independently of unreadable or locally invalid appointment text.
          final epochKey = _epochKey(owner);
          final epoch = const Uuid().v4();
          await _store.write(key: epochKey, value: epoch);
          await _flushLocal();
          if (await _store.read(key: epochKey) != epoch) {
            throw StateError('暂停失败');
          }
          await _store.delete(key: _letterKey(owner, 'prompt'));
          await _flushLocal();
          if (await _store.read(key: _letterKey(owner, 'prompt')) != null) {
            throw StateError('关闭失败');
          }
          await _verifyOwner(owner, revision);
          if (scope != receiptScope.value) {
            throw const ApiFailure('session_changed');
          }
        }
        if (select == PersonalStage.off) {
          await _store.delete(key: key);
        } else {
          await _store.write(key: key, value: select.name);
        }
        await _flushLocal();
        final saved = await _store.read(key: key);
        if (saved != (select == PersonalStage.off ? null : select.name)) {
          throw StateError('个人设置保存失败');
        }
        result = select;
      }
      await _verifyOwner(owner, revision);
    });
    return result;
  }

  static String _letterKey(String owner, String slot) =>
      '${sha256.convert(utf8.encode("${_localKey(owner)}.$slot"))}.data';

  Future<String> recoveryEpoch(String owner, int revision) async {
    final epoch = await _store.read(key: _epochKey(owner));
    if (epoch == null ||
        await personalStage(owner, revision) != PersonalStage.recovery ||
        epoch != await _store.read(key: _epochKey(owner))) {
      throw StateError('inactive');
    }
    return epoch;
  }

  static String _epochKey(String owner) =>
      "${_letterKey(owner, 'epoch')}.epoch";

  Future<CheckCalendar> _readChecks(String owner) async {
    final epoch = await _store.read(key: _epochKey(owner)) ?? 'initial';
    final raw = await _store.read(key: _letterKey(owner, 'checks'));
    if (raw == null) {
      return (times: const <String>[], remind: false, version: epoch);
    }
    final data = jsonDecode(raw) as Map<String, dynamic>;
    final times = List<String>.from(data['times'] as List);
    // Validate stored wall-clock fields independently of the current zone.
    if (times.any(
      (e) => DateTime.tryParse('${e}Z')?.toString().substring(0, 16) != e,
    )) {
      throw const FormatException();
    }
    return (
      times: List<String>.unmodifiable(times),
      remind: data['remind'] as bool && data['epoch'] == epoch,
      version: '$epoch:${data["id"] as String}',
    );
  }

  Future<void> _saveChecks(String owner, CheckCalendar next) async {
    final key = _letterKey(owner, 'checks');
    final value = jsonEncode({
      'times': next.times,
      'remind': next.remind,
      'epoch': next.version.split(':').first,
      'id': const Uuid().v4(),
    });
    await _store.write(key: key, value: value);
    await _flushLocal();
    if (await _store.read(key: key) != value) throw StateError('保存失败');
  }

  Future<WeekBook> weekBook(
    String owner,
    int revision, {
    required bool Function() active,
    String? expected,
    String? base,
    WeekNote? note,
    bool? hidden,
  }) async {
    final scope = receiptScope.value;
    late WeekBook result;
    await _change(() async {
      Future<void> verify() async {
        await _verifyOwner(owner, revision);
        if (!active() || scope != receiptScope.value) {
          throw const ApiFailure('session_changed');
        }
      }

      await verify();
      final key = _letterKey(owner, 'week-guide');
      final before = await _store.read(key: key);
      final stage = await _store.read(key: '${_localKey(owner)}.entry');
      final epoch = await _store.read(key: _epochKey(owner));
      WeekBook read(String? raw) {
        try {
          return WeekBook.read(raw, '$epoch:$stage');
        } catch (_) {
          throw StateError('无法读取手册');
        }
      }

      if (stage != PersonalStage.pregnant.name) {
        throw const ApiFailure('session_changed');
      }
      result = read(before);
      await verify();
      if (base == null && note == null && hidden == null) return;
      if (expected != result.version) throw StateError('手册已变化');
      final encoded = result.append(
        const Uuid().v4(),
        base: base,
        note: note,
        hidden: hidden,
      );
      try {
        await _store.write(key: key, value: encoded);
        await _flushLocal();
        final saved = await _store.read(key: key);
        if (saved != encoded) throw StateError('写入失败');
        result = read(saved);
        await verify();
      } catch (_) {
        // The identity queue also serializes rollback with sign-out and closure.
        if (before == null) {
          await _store.delete(key: key);
        } else {
          await _store.write(key: key, value: before);
        }
        await _flushLocal();
        if (await _store.read(key: key) != before) throw StateError('请重新核对资料');
        rethrow;
      }
    });
    return result;
  }

  Future<String> reviewData(
    String owner,
    int revision,
    bool Function() active, {
    required bool draft,
    bool sharing = false,
    String? expected,
    String? next,
  }) async {
    late String result;
    await _change(() async {
      Future<void> verify() async {
        await _verifyOwner(owner, revision);
        if (!active()) throw const ApiFailure('session_changed');
      }

      await verify();
      final key = _letterKey(
        owner,
        sharing
            ? 'sharing-note'
            : draft
            ? 'review-draft'
            : 'reviews',
      );
      result = await _store.read(key: key) ?? '[]';
      await verify();
      if (next != null) {
        if (expected != result) throw const ApiFailure('session_changed');
        await _store.write(key: key, value: next);
        await _flushLocal();
        result = (await _store.read(key: key))!;
        if (result != next) throw const ApiFailure('storage');
        await verify();
      }
    });
    return result;
  }

  Future<String> mealNotes(
    String owner,
    int revision,
    bool Function() active, {
    String? expected,
    String? next,
  }) async {
    late String result;
    await _change(() async {
      Future<void> verify() async {
        await _verifyOwner(owner, revision);
        if (!active()) throw const ApiFailure('session_changed');
      }

      await verify();
      final key = _letterKey(owner, 'meal-notes');
      result = await _store.read(key: key) ?? '{}';
      await verify();
      if (next != null) {
        if (expected != result) throw const ApiFailure('session_changed');
        await _store.write(key: key, value: next);
        result = (await _store.read(key: key))!;
        if (result != next) throw const ApiFailure('storage');
        await verify();
      }
    });
    return result;
  }

  Future<String> systemSamples(
    String owner,
    int revision,
    bool Function() active, {
    bool bind = false,
    bool useSystem = false,
    bool release = false,
    String? expected,
    String? next,
  }) async {
    late String result;
    await _change(() async {
      Future<void> verify() async {
        await _verifyOwner(owner, revision);
        if (!active()) throw const ApiFailure('session_changed');
      }

      await verify();
      final key = _letterKey(owner, 'system-samples');
      if (bind || useSystem || release) {
        const binding = 'system-health-owner-v1';
        const used = 'system-health-attempted-v1';
        final previous = await _store.read(key: binding);
        await verify();
        if (bind && previous == null) {
          await _store.write(key: binding, value: key);
        }
        if (await _store.read(key: binding) != key) {
          throw const ApiFailure('device_bound');
        }
        await verify();
        if (release) {
          if ((Platform.isAndroid || await _store.read(key: used) != null) &&
              await const MethodChannel('yangyang/system-health')
                      .invokeMethod<bool>('canRelease') !=
                  true) {
            throw const ApiFailure('still_authorized');
          }
          await verify();
          await _store.delete(key: binding);
          await _store.delete(key: used);
        } else if (useSystem) {
          await _store.write(key: used, value: '1');
        }
      }
      result = await _store.read(key: key) ?? '[]';
      await verify();
      if (next != null) {
        if (result != expected) throw const ApiFailure('session_changed');
        await _store.write(key: key, value: next);
        result = (await _store.read(key: key))!;
        if (result != next) throw const ApiFailure('storage');
        await verify();
      }
    });
    return result;
  }

  Future<HealthLog> healthLog(
    String owner,
    int revision, {
    required bool Function() active,
    String? expected,
    String? original,
    String? date,
    List<String>? notes,
  }) async {
    final scope = receiptScope.value;
    final draft = notes?.toList();
    late HealthLog result;
    await _change(() async {
      Future<void> verify() async {
        await _verifyOwner(owner, revision);
        if (!active() || scope != receiptScope.value) {
          throw const ApiFailure('session_changed');
        }
      }

      await verify();
      final key = _letterKey(owner, 'health-calendar');
      final before = await _store.read(key: key);
      final stage = await _store.read(key: '${_localKey(owner)}.entry');
      final epoch = await _store.read(key: _epochKey(owner));
      HealthLog read(String? raw) {
        try {
          return readHealthLog(raw, '$epoch:$stage');
        } catch (_) {
          throw StateError('无法读取日历');
        }
      }

      result = read(before);
      await verify();
      if (original == null && date == null && draft == null) return;
      final days = {...result.days};
      if (expected != result.version ||
          (original != null && days.remove(original) == null)) {
        throw StateError('记录已变化');
      }
      if (date != null && draft != null) {
        validateDay(date, draft);
        if (days.containsKey(date)) {
          throw const FormatException('当天已有记录，请更正原记录');
        }
        days[date] = draft;
      } else if (original == null || date != null || draft != null) {
        throw StateError('操作不完整');
      }
      final encoded = jsonEncode({'version': const Uuid().v4(), 'days': days});
      try {
        await _store.write(key: key, value: encoded);
        await _flushLocal();
        final saved = await _store.read(key: key);
        if (saved != encoded) throw StateError('写入失败');
        result = read(saved);
        await verify();
      } catch (_) {
        // The identity queue also serializes rollback with sign-out and closure.
        if (before == null) {
          await _store.delete(key: key);
        } else {
          await _store.write(key: key, value: before);
        }
        await _flushLocal();
        if (await _store.read(key: key) != before) throw StateError('请重新核对资料');
        rethrow;
      }
    });
    return result;
  }

  Future<PreparationFolder> preparation(
    String owner,
    int revision, {
    required bool Function() active,
    String? expected,
    int? index,
    PreparationRecord? record,
    bool report = false,
  }) async {
    final scope = receiptScope.value;
    late PreparationFolder result;
    await _change(() async {
      Future<void> verify() async {
        final stage = await _store.read(key: '${_localKey(owner)}.entry');
        await _verifyOwner(owner, revision);
        if (!active() ||
            scope != receiptScope.value ||
            stage !=
                (report ? PersonalStage.pregnant : PersonalStage.preparing)
                    .name) {
          throw const ApiFailure('session_changed');
        }
      }

      await verify();
      final key = _letterKey(owner, report ? 'reports' : 'preparation');
      final before = await _store.read(key: key);
      // A pause followed by a new selection must invalidate pending drafts.
      final epoch = await _store.read(key: _epochKey(owner)) ?? 'initial';
      Future<PreparationFolder> read(String? raw) async {
        final data = await decodeFolder(raw);
        if (data.records.any((e) => (e.checked != null) != report)) {
          throw const FormatException();
        }
        return (version: '$epoch:${data.version}', records: data.records);
      }

      result = await read(before);
      await verify();
      if (expected == null && index == null && record == null) return;
      if (expected != result.version) throw StateError('资料已变更');
      final next = result.records.toList();
      if (record != null && (record.checked != null) != report) {
        throw const FormatException();
      }
      await record?.validate();
      if (index == null) {
        next.add(record!);
      } else if (record == null) {
        next.removeAt(index);
      } else {
        next[index] = record;
      }
      final encoded = encodeFolder((version: const Uuid().v4(), records: next));
      await verify();
      try {
        await _store.write(key: key, value: encoded);
        await _flushLocal();
        final saved = await _store.read(key: key);
        if (saved != encoded) throw StateError('写入失败');
        result = await read(saved);
        await verify();
      } catch (_) {
        // The identity queue also serializes rollback with sign-out and closure.
        if (before == null) {
          await _store.delete(key: key);
        } else {
          await _store.write(key: key, value: before);
        }
        await _flushLocal();
        if (await _store.read(key: key) != before) throw StateError('请重新核对资料');
        rethrow;
      }
    });
    return result;
  }

  Future<CheckCalendar> checks(
    String owner,
    int revision, {
    required bool Function() active,
    bool history = false,
    String? expected,
    List<String>? replace,
    bool? remind,
  }) async {
    final scope = receiptScope.value;
    late CheckCalendar result;
    await _change(() async {
      Future<void> verify() async {
        await _verifyOwner(owner, revision);
        if (!active() || scope != receiptScope.value) {
          throw const ApiFailure('session_changed');
        }
      }

      await verify();
      final stage = await _store.read(key: '${_localKey(owner)}.entry');
      if (history ? stage != null : stage != PersonalStage.pregnant.name) {
        throw StateError('入口已变化');
      }
      result = await _readChecks(owner);
      await verify();
      if (expected != null && result.version != expected) {
        throw StateError('记录已变化');
      }
      if (replace != null || remind != null) {
        final times = List.of(replace ?? result.times)..sort();
        if (history ||
            expected == null ||
            times.length > 100 ||
            times.toSet().length != times.length ||
            times.any(
              (e) => !result.times.contains(e) && checkMinute(e) == null,
            )) {
          throw StateError('请核对时间');
        }
        await _saveChecks(owner, (
          times: times,
          remind: times.isNotEmpty && (remind ?? result.remind),
          version: result.version,
        ));
        result = await _readChecks(owner);
        await verify();
      }
    });
    return result;
  }

  Future<bool> letterReminder(
    String owner,
    int revision, {
    bool? enable,
    bool Function()? active,
  }) async {
    final scope = receiptScope.value;
    var result = false;
    await _change(() async {
      Future<void> verify() async {
        await _verifyOwner(owner, revision);
        if (scope != receiptScope.value || active?.call() == false) {
          throw const ApiFailure('session_changed');
        }
      }

      await verify();
      final key = _letterKey(owner, 'prompt');
      if (await _store.read(key: '${_localKey(owner)}.entry') !=
          PersonalStage.pregnant.name) {
        throw const ApiFailure('session_changed');
      }
      await verify();
      if (enable != null) {
        await _store.write(key: key, value: enable ? '1' : '0');
        await _flushLocal();
      }
      result = await _store.read(key: key) == '1';
      await verify();
      if (enable != null && result != enable) throw StateError('提醒未保存');
    });
    return result;
  }

  Future<String?> milkDraft(
    String target,
    int revision,
    bool Function() active, {
    String? expected,
    String? replace,
  }) async {
    String? value;
    await _change(() async {
      final owner = await diaryOwner() ?? '';
      await _verifyOwner(owner, revision);
      final key = _letterKey(owner, 'milk-drafts');
      final drafts = jsonDecode(
        await _store.read(key: key) ?? '{}',
      ) as Map<String, dynamic>;
      value = drafts[target];
      if (replace == null) return;
      if (value != expected || !active()) {
        throw const ApiFailure('draft_changed');
      }
      if (replace.isEmpty) {
        drafts.remove(target);
      } else {
        drafts[target] = replace;
      }
      await _verifyOwner(owner, revision);
      if (!active()) throw const ApiFailure('session_changed');
      await _store.write(key: key, value: jsonEncode(drafts));
    });
    return value;
  }

  Future<ObjectBook> objectBook(
    String owner,
    int revision,
    LetterChild child,
    bool Function() active, {
    Map<String, dynamic>? change,
  }) async {
    late ObjectBook book;
    await _change(() async {
      final key = _letterKey(owner, 'objects.v1.${child.target}');
      final raw = await _store.read(key: key);
      book = ObjectBook(raw == null ? [] : jsonDecode(raw) as List);
      final author = change == null
          ? ''
          : (await authenticated((api, t) => api.myProfile(t))).nickname;
      if (!(await letterChildren(owner, revision)).contains(child) ||
          !active()) {
        throw const ApiFailure('session_changed');
      }
      if (change != null) {
        book.apply(change, author);
        await _store.write(key: key, value: jsonEncode(book.rows));
        await _verifyOwner(owner, revision);
      }
    });
    return book;
  }

  Future<PlayBook> playBook(
    String owner,
    int revision,
    String family,
    List<LetterChild> people,
    bool Function() active, {
    Map<String, dynamic>? change,
  }) async {
    final book = PlayBook();
    await _change(() async {
      final key = _letterKey(owner, 'play.v1.$family');
      final raw = await _store.read(key: key);
      if (raw != null) {
        final data = jsonDecode(raw);
        for (final name in data['marks'] as List) {
          book.apply(family, {'mark': name, 'on': true});
        }
        for (final row in data['rows'] as List) {
          book.apply(family, row as Map<String, dynamic>, restoring: true);
        }
      }
      final current = (await letterChildren(
        owner,
        revision,
      )).where((c) => c.target.startsWith('$family/')).toSet();
      if (!active() ||
          people.isEmpty ||
          current.length != people.length ||
          !current.containsAll(people)) {
        throw const ApiFailure('session_changed');
      }
      if (change != null) {
        book.apply(family, change);
        if (change.containsKey('id') &&
            !current
                .map((c) => c.target)
                .toSet()
                .containsAll(change['who'] as List)) {
          throw const ApiFailure('care_read_only');
        }
        await _store.write(key: key, value: jsonEncode(book.data));
        await _verifyOwner(owner, revision);
      }
    });
    return book;
  }

  Future<FoodBook> foodBook(
    String target,
    int revision, {
    List<String>? entry,
  }) async {
    final book = FoodBook();
    if (target.isEmpty || target.startsWith('preview:')) {
      throw const ApiFailure('care_read_only');
    }
    await _change(() async {
      final owner = await diaryOwner() ?? '';
      await _verifyOwner(owner, revision);
      await authenticatedOwner(
        owner,
        (api, token) => api.feedHistory(FeedScope(target: target), token),
      );
      final key = _letterKey(owner, 'food.book.v1.$target');
      final saved = jsonDecode(await _store.read(key: key) ?? '[]') as List;
      try {
        for (final row in saved) {
          book.restore((row as List).cast<String>());
        }
      } on FormatException {
        throw const ApiFailure('local_data');
      }
      await _verifyOwner(owner, revision);
      if (entry != null) {
        book.add(entry);
        if (book.rows.length > saved.length) {
          await _store.write(key: key, value: jsonEncode(book.rows));
        }
        await _verifyOwner(owner, revision);
      }
    });
    return book;
  }

  Future<Set<String>> recipeMarks(
    String target,
    int revision, {
    String? toggle,
  }) async {
    final marks = <String>{};
    await _change(() async {
      final owner = await diaryOwner() ?? '';
      await _verifyOwner(owner, revision);
      final key = _letterKey(owner, 'recipes.v1.$target');
      marks.addAll(
        (jsonDecode(await _store.read(key: key) ?? '[]') as List)
            .cast<String>(),
      );
      await _verifyOwner(owner, revision);
      if (toggle != null) {
        if (!marks.add(toggle)) marks.remove(toggle);
        await _store.write(key: key, value: jsonEncode(marks.toList()));
      }
    });
    return marks;
  }

  Future<FeedRequest?> feedingDraft(
    String target,
    int revision, {
    FeedRequest? save,
    String? expectedId,
    String? remove,
  }) async {
    FeedRequest? result;
    await _change(() async {
      final owner = await diaryOwner() ?? '';
      await _verifyOwner(owner, revision);
      final key = _letterKey(owner, 'feeding-drafts');
      final drafts = jsonDecode(
        await _store.read(key: key) ?? '{}',
      ) as Map<String, dynamic>;
      if (drafts[target] != null) result = FeedRequest.fromJson(drafts[target]);
      if (save != null) {
        if (result?.requestId != expectedId || save.target != target) {
          throw const ApiFailure('draft_changed');
        }
        drafts[target] = save.toJson();
      } else if (remove != null &&
          (remove == 'all' || result?.requestId == remove)) {
        drafts.remove(target);
      } else {
        return;
      }
      await _verifyOwner(owner, revision);
      if (drafts.isEmpty) {
        await _store.delete(key: key);
      } else {
        await _store.write(key: key, value: jsonEncode(drafts));
      }
    });
    return result;
  }

  // Only the identity and current authority are requested from the service.
  Future<List<Map<String, dynamic>>> medication(
    String target,
    String label,
    int revision,
    bool Function() live, {
    List<Map<String, dynamic>>? expected,
    String? name,
    DateTime? at,
    int? undo,
    int? share,
    void Function(String)? readPlan,
    String? expectedPlan,
    String? nextPlan,
    int? stockIndex,
    Future<void> Function(String owner, String record)? stockOperation,
    void Function(List<MedicationFact>)? receive,
  }) async {
    final owner = await diaryOwner() ?? '';
    late List<Map<String, dynamic>> rows;
    await _change(() async {
      await _verifyOwner(owner, revision);
      if (!live()) throw const ApiFailure('session_changed');
      final profile = await authenticated((api, t) => api.myProfile(t));
      if (profile.yangyangId != owner) {
        throw const ApiFailure('session_changed');
      }
      LetterChild? child;
      if (target != 'self') {
        final children = await letterChildren(owner, revision);
        child = children.singleWhere(
          (c) => c.target == target && c.label == label,
        );
      }
      final key = _letterKey(owner, 'medication');
      final raw = await _store.read(key: key);
      final book = jsonDecode(raw ?? '{}') as Map<String, dynamic>;
      rows = List<Map<String, dynamic>>.from(book[target] ?? []);
      await _verifyOwner(owner, revision);
      if (!live()) throw const ApiFailure('session_changed');
      Future<MedicationHistory> remote(int? index, bool withdraw) async {
        if (child == null || !live()) throw const ApiFailure('session_changed');
        return authenticatedOwner(owner, (api, token) async {
          if (!live()) throw const ApiFailure('session_changed');
          final current = await api.medicationHistory(
            FeedScope(target: target),
            token,
          );
          await _verifyOwner(owner, revision);
          if (!live()) throw const ApiFailure('session_changed');
          if (index == null) return current;
          final row = rows[index];
          final String id = row['syncId'];
          if (withdraw) {
            return api.medicationWithdraw(
              MedicationKey(target: target, id: id),
              token,
            );
          }
          if (row['undone'] != null) throw const ApiFailure('changed');
          return api.medicationShare(
            MedicationUpload(
              target: target,
              id: id,
              name: row['name'],
              occurred: row['at'],
              confirmed: row['confirmed'],
            ),
            token,
          );
        });
      }

      var before = raw;
      Future<void> persist(String? before) async {
        book[target] = rows;
        await _saveChildBook(
          key,
          before,
          jsonEncode(book),
          owner,
          revision,
          child,
          () async {
            final current = await authenticated((api, t) => api.myProfile(t));
            await _verifyOwner(owner, revision);
            if (!live() || current.yangyangId != owner) {
              throw const ApiFailure('session_changed');
            }
          },
        );
      }

      final planKey = 'plan:$target';
      final plan = jsonEncode(book[planKey] ?? {});
      readPlan?.call(plan);
      if (nextPlan != null) {
        if (expectedPlan != plan || jsonEncode(expected) != jsonEncode(rows)) {
          throw const ApiFailure('changed');
        }
        book[planKey] = jsonDecode(nextPlan);
        await persist(before);
        readPlan?.call(nextPlan);
        return;
      }
      if (expected == null) {
        if (receive != null) receive((await remote(null, false)).items);
        return;
      }
      if (jsonEncode(expected) != jsonEncode(rows)) {
        throw const ApiFailure('changed');
      }
      if (stockIndex != null) {
        final row = rows[stockIndex];
        if (row['withdrawing'] == true ||
            row['confirmed'] == null ||
            (row['undone'] != null && row['stockId'] == null)) {
          throw const ApiFailure('changed');
        }
        if (row['stockId'] == null) {
          row['stockId'] = const Uuid().v4();
          await persist(before);
        }
        if (!live()) throw const ApiFailure('session_changed');
        await stockOperation!(owner, row['stockId']);
        return;
      }
      final now = DateTime.now().toUtc();
      if (share != null) {
        if (child == null ||
            rows[share]['undone'] != null ||
            rows[share]['withdrawing'] == true) {
          throw const ApiFailure('changed');
        }
        rows[share]['syncId'] ??= const Uuid().v4();
      } else if (undo != null) {
        if (rows[undo]['undone'] != null) throw const ApiFailure('changed');
        if (rows[undo]['syncId'] != null) {
          if (rows[undo]['withdrawing'] != true) {
            rows[undo]['withdrawing'] = true;
            await persist(before);
            before = jsonEncode(book);
          }
          await remote(undo, true);
          rows[undo].remove('withdrawing');
          if (!live()) throw const ApiFailure('session_changed');
        }
        rows[undo]['undone'] = now.toIso8601String();
      } else {
        if (name == null ||
            name.trim().isEmpty ||
            at == null ||
            at.isAfter(now)) {
          throw const ApiFailure('invalid');
        }
        rows.add({
          'name': name,
          'at': at.toUtc().toIso8601String(),
          'author': profile.nickname,
          'confirmed': now.toIso8601String(),
        });
      }
      await persist(before);
      if (share != null) {
        final result = await remote(share, false);
        if (!live()) throw const ApiFailure('session_changed');
        receive?.call(result.items);
      }
    });
    return rows;
  }

  Future<BowelRequest?> bowelDraft(
    String target,
    int revision, {
    BowelRequest? save,
    String? expectedId,
    String? remove,
  }) async {
    BowelRequest? result;
    await _change(() async {
      final owner = await diaryOwner() ?? '';
      await _verifyOwner(owner, revision);
      final key = _letterKey(owner, 'bowel-drafts');
      final drafts = jsonDecode(
        await _store.read(key: key) ?? '{}',
      ) as Map<String, dynamic>;
      if (drafts[target] != null) {
        result = BowelRequest.fromJson(drafts[target]);
      }
      if (save != null) {
        if (result?.requestId != expectedId || save.target != target) {
          throw const ApiFailure('draft_changed');
        }
        drafts[target] = save.toJson();
      } else if (remove != null && result?.requestId == remove) {
        drafts.remove(target);
      } else {
        return;
      }
      await _verifyOwner(owner, revision);
      if (drafts.isEmpty) {
        await _store.delete(key: key);
      } else {
        await _store.write(key: key, value: jsonEncode(drafts));
      }
    });
    return result;
  }

  Future<SleepDraft?> sleepDraft(
    String target,
    int revision, {
    SleepDraft? save,
    String? expectedId,
    String? remove,
  }) async {
    SleepDraft? result;
    await _change(() async {
      final owner = await diaryOwner() ?? '';
      await _verifyOwner(owner, revision);
      final key = _letterKey(owner, 'sleep-drafts');
      final drafts = jsonDecode(
        await _store.read(key: key) ?? '{}',
      ) as Map<String, dynamic>;
      if (drafts[target] != null) {
        result = SleepDraft(
          SleepRequest.fromJson(drafts[target]),
          drafts[target]['sleepId'],
          drafts[target]['resumed'],
        );
        if (result!.request.target != target) {
          throw const ApiFailure('draft_changed');
        }
      }
      if (save != null) {
        if (result?.requestId != expectedId || save.request.target != target) {
          throw const ApiFailure('draft_changed');
        }
        drafts[target] = {
          ...save.request.toJson(),
          'sleepId': save.sleepId,
          'resumed': save.resumed,
        };
      } else if (remove != null && result?.requestId == remove) {
        drafts.remove(target);
      } else {
        return;
      }
      await _verifyOwner(owner, revision);
      if (drafts.isEmpty) {
        await _store.delete(key: key);
      } else {
        await _store.write(key: key, value: jsonEncode(drafts));
      }
    });
    return result;
  }

  Future<List<LetterChild>> letterChildren(String owner, int revision) async {
    final scope = receiptScope.value;
    final token = await _store.read(key: sessionKey);
    await _verifyOwner(owner, revision);
    if (token == null || scope != receiptScope.value) {
      throw const ApiFailure('session_changed');
    }
    final items = (await _api.managedChildren(token)).items;
    await _verifyOwner(owner, revision);
    if (scope != receiptScope.value) throw const ApiFailure('session_changed');
    return [
      for (final c in items)
        (
          storyRef: c.storyRef,
          target: '${c.familyId}/${c.childRef}/${c.authorizationRef}',
          label:
              '${c.familyName}（${c.familyId.substring(0, 8)}） · 档案 ${c.childNumber} · ${c.childName}（${c.childRef.substring(0, 8)}）',
          version: c.rosterVersion,
        ),
    ];
  }

  Future<void> _checkStoryAccess(
    String owner,
    int revision,
    LetterChild child,
  ) async {
    if (!(await letterChildren(owner, revision)).contains(child)) {
      throw StateError('请重新核对档案');
    }
  }

  Future<List<BabyLetter>> storyLetters(
    String owner,
    int revision,
    LetterChild child, {
    required bool Function() active,
  }) async {
    final scope = receiptScope.value;
    final rows = await letters(owner, revision, active: active);
    await _checkStoryAccess(owner, revision, child);
    if (!active() || scope != receiptScope.value) {
      throw const ApiFailure('session_changed');
    }
    return rows.where((row) => row.target == child.target).toList();
  }

  Future<void> _saveChildBook(
    String key,
    String? raw,
    String encoded,
    String owner,
    int revision,
    LetterChild? child,
    Future<void> Function() verify,
  ) async {
    try {
      await _store.write(key: key, value: encoded);
      await _flushLocal();
      if (await _store.read(key: key) != encoded) {
        throw StateError('无法核对本机保存结果');
      }
      if (child != null) await _checkStoryAccess(owner, revision, child);
      await verify();
    } catch (_) {
      if (raw == null) {
        await _store.delete(key: key);
      } else {
        await _store.write(key: key, value: raw);
      }
      await _flushLocal();
      if (await _store.read(key: key) != raw) {
        throw StateError('请重新核对资料');
      }
      rethrow;
    }
  }

  Future<PersonalLinks> personalLinks(
    String owner,
    int revision, {
    required bool Function() active,
    PersonalLinks? expected,
    bool? mood,
    bool? anniversary,
  }) async {
    final scope = receiptScope.value;
    Future<void> verify() async {
      await _verifyOwner(owner, revision);
      if (!active() || scope != receiptScope.value) {
        throw const ApiFailure('session_changed');
      }
    }

    late PersonalLinks result;
    await _change(() async {
      await verify();
      final key = _letterKey(owner, 'personal-links');
      final raw = await _store.read(key: key);
      final row = raw == null
          ? <String, dynamic>{}
          : jsonDecode(raw) as Map<String, dynamic>;
      result = (
        mood: row['mood'] as bool? ?? false,
        anniversary: row['anniversary'] as bool? ?? false,
        version: row['version'] as int? ?? 0,
      );
      await verify();
      if (expected == null) return;
      final m = mood ?? expected.mood, a = anniversary ?? expected.anniversary;
      if (result.mood == m && result.anniversary == a) return;
      if (expected != result) throw StateError('请重新核对常用入口');
      result = (mood: m, anniversary: a, version: result.version + 1);
      await _saveChildBook(
        key,
        raw,
        jsonEncode({'mood': m, 'anniversary': a, 'version': result.version}),
        owner,
        revision,
        null,
        verify,
      );
    });
    return result;
  }

  String _homeSlot(LetterChild child) =>
      '${child.target.split('/').first}/${child.storySlot}';
  HomeChoice _choice(Map<String, dynamic> book, LetterChild child) {
    final slot = _homeSlot(child);
    final row = book[slot] as Map<String, dynamic>?;
    return row == null
        ? (entry: null, hidden: false, version: 0)
        : (
            hidden: row['hidden'] as bool? ?? false,
            entry: HomeEntry.values.byName(row['entry'] as String),
            version: row['version'] as int,
          );
  }

  Future<Map<LetterChild, HomeChoice>> homeChoices(
    String owner,
    int revision, {
    bool settings = false,
  }) async {
    final scope = receiptScope.value;
    final result = <LetterChild, HomeChoice>{};
    await _change(() async {
      await _verifyOwner(owner, revision);
      final raw = await _store.read(key: _letterKey(owner, 'home-choices'));
      if (!settings && raw == null) return;
      final book = raw == null
          ? <String, dynamic>{}
          : jsonDecode(raw) as Map<String, dynamic>;
      for (final child in await letterChildren(owner, revision)) {
        result[child] = _choice(book, child);
      }
      if (scope != receiptScope.value) {
        throw const ApiFailure('session_changed');
      }
    });
    return result;
  }

  Future<List<CustomEvent>> customEvents(
    String owner,
    int revision,
    LetterChild child, {
    required bool Function() active,
    CustomAppend? append,
  }) async {
    final scope = receiptScope.value;
    final time = _eventClock().toLocal();
    Future<void> verify() async {
      await _verifyOwner(owner, revision);
      if (!active() || scope != receiptScope.value) {
        throw const ApiFailure('session_changed');
      }
    }

    final result = <CustomEvent>[];
    await _change(() async {
      await verify();
      await _checkStoryAccess(owner, revision, child);
      final key = _letterKey(owner, 'custom-events');
      final raw = await _store.read(key: key);
      final book = raw == null
          ? <String, dynamic>{}
          : jsonDecode(raw) as Map<String, dynamic>;
      final slot = _homeSlot(child);
      final rows = (book[slot] as List<dynamic>?) ?? <dynamic>[];
      for (final row in rows) {
        result.add((
          name: row['name'] as String,
          time: DateTime.parse(row['time'] as String),
        ));
      }
      await verify();
      if (append == null) return;
      final name = append.name.trim();
      if (name.isEmpty ||
          name.characters.length > 20 ||
          const {'阅读', '喂养'}.contains(name)) {
        throw ArgumentError();
      }
      if (append.version != rows.length ||
          append.create == result.any((e) => e.name == name)) {
        throw StateError('请重新核对常用记录');
      }
      rows.add({'name': name, 'time': time.toIso8601String()});
      book[slot] = rows;
      await _saveChildBook(
        key,
        raw,
        jsonEncode(book),
        owner,
        revision,
        child,
        verify,
      );
      result.add((name: name, time: time));
    });
    return result;
  }

  Future<HomeChoice> homeChoice(
    String owner,
    int revision,
    LetterChild child, {
    required bool Function() active,
    required HomeChoice expected,
    required HomeEntry choose,
    bool hidden = false,
  }) async {
    final scope = receiptScope.value;
    Future<void> verify() async {
      await _verifyOwner(owner, revision);
      if (!active() || scope != receiptScope.value) {
        throw const ApiFailure('session_changed');
      }
    }

    late HomeChoice result;
    await _change(() async {
      await verify();
      final key = _letterKey(owner, 'home-choices');
      final raw = await _store.read(key: key);
      final book = raw == null
          ? <String, dynamic>{}
          : jsonDecode(raw) as Map<String, dynamic>;
      final slot = _homeSlot(child);
      result = _choice(book, child);
      await _checkStoryAccess(owner, revision, child);
      await verify();
      if (result.entry == choose && result.hidden == hidden) return;
      if (expected != result) throw StateError('请重新核对首页');
      result = (entry: choose, hidden: hidden, version: result.version + 1);
      book[slot] = {
        'hidden': hidden,
        'entry': choose.name,
        'version': result.version,
      };
      await _saveChildBook(
        key,
        raw,
        jsonEncode(book),
        owner,
        revision,
        child,
        verify,
      );
    });
    return result;
  }

  Future<List<FirstMoment>> firstMoments(
    String owner,
    int revision,
    LetterChild? child, {
    required bool Function() active,
    FirstMoment? change,
  }) async {
    final scope = receiptScope.value;
    change?.validate();
    Future<void> verify() async {
      await _verifyOwner(owner, revision);
      if (!active() || scope != receiptScope.value) {
        throw const ApiFailure('session_changed');
      }
    }

    late List<FirstMoment> rows;
    await _change(() async {
      await verify();
      final key = _letterKey(owner, 'first-moments');
      final raw = await _store.read(key: key);
      final book = raw == null
          ? <String, dynamic>{}
          : jsonDecode(raw) as Map<String, dynamic>;
      final slot = child?.storySlot ?? 'self';
      final entries = Map<String, bool>.from(book[slot] as Map? ?? {});
      if (child != null) await _checkStoryAccess(owner, revision, child);
      await verify();
      if (change != null) {
        final id = jsonEncode([change.day, change.title]);
        if (!change.marked && !entries.containsKey(id)) {
          throw StateError('记录已变化');
        }
        if (entries[id] != change.marked) {
          entries[id] = change.marked;
          book[slot] = entries;
          await _saveChildBook(
            key,
            raw,
            jsonEncode(book),
            owner,
            revision,
            child,
            verify,
          );
        }
      }
      rows = entries.entries.map((e) {
        final fields = List<String>.from(jsonDecode(e.key));
        return FirstMoment(fields.first, fields.last, e.value);
      }).toList()..sort((a, b) => b.day.compareTo(a.day));
    });
    return List.unmodifiable(rows);
  }

  Future<List<String>> birthStories(
    String owner,
    int revision,
    LetterChild child, {
    required bool Function() active,
    List<String>? expected,
    String? body,
  }) async {
    final scope = receiptScope.value;
    final before = expected?.toList();
    Future<void> verify() async {
      await _verifyOwner(owner, revision);
      if (!active() || scope != receiptScope.value) {
        throw const ApiFailure('session_changed');
      }
    }

    late List<String> rows;
    await _change(() async {
      await verify();
      final key = _letterKey(owner, 'birth-stories');
      final raw = await _store.read(key: key);
      final book = raw == null
          ? <String, dynamic>{}
          : jsonDecode(raw) as Map<String, dynamic>;
      final slot = child.storySlot;
      rows = List<String>.from(book[slot] as List? ?? []);
      await _checkStoryAccess(owner, revision, child);
      await verify();
      if (body == null) return;
      final text = body.trim();
      if (text.isEmpty || text.characters.length > 2000) {
        throw const FormatException('请写下 1 至 2000 字');
      }
      if (!listEquals(before, rows) || rows.contains(text)) {
        throw StateError('请先回看已有故事');
      }
      book[slot] = rows..add(text);
      await _saveChildBook(
        key,
        raw,
        jsonEncode(book),
        owner,
        revision,
        child,
        verify,
      );
    });
    return List.unmodifiable(rows);
  }

  Future<List<BabyLetter>> letters(
    String owner,
    int revision, {
    List<BabyLetter>? expected,
    String? body,
    int? index,
    LetterChild? child,
    bool Function()? active,
  }) async {
    final scope = receiptScope.value;
    final before = expected?.toList();
    Future<void> verify() async {
      await _verifyOwner(owner, revision);
      if (scope != receiptScope.value || active?.call() == false) {
        throw const ApiFailure('session_changed');
      }
    }

    if (child != null) {
      await verify();
      if (index == null ||
          !(await letterChildren(owner, revision)).contains(child)) {
        throw StateError('请重新核对档案');
      }
    }
    late List<BabyLetter> rows;
    await _change(() async {
      await verify();
      final key = _letterKey(owner, 'letters');
      final raw = await _store.read(key: key);
      rows = [
        if (raw != null)
          for (final row in jsonDecode(raw) as List)
            switch (row) {
              [String text, String date, String? target] => (
                body: text,
                date: date,
                target: target,
              ),
              _ => throw StateError('无法核对原信'),
            },
      ];
      await verify();
      if (body == null && index == null) return;
      if (!listEquals(before, rows)) throw StateError('请重新读取');
      if (index != null) {
        final old = rows[index];
        rows[index] = (body: old.body, date: old.date, target: child?.target);
      } else {
        final text = body!.trim();
        if (text.isEmpty || text.characters.length > 2000) {
          throw const FormatException('请写下 1 至 2000 字');
        }
        rows.add((
          body: text,
          date: DateTime.now().toIso8601String().split('T').first,
          target: null,
        ));
      }
      final encoded = jsonEncode([
        for (final r in rows) [r.body, r.date, r.target],
      ]);
      await _store.write(key: key, value: encoded);
      await _flushLocal();
      if (await _store.read(key: key) != encoded) throw StateError('无法核对信件');
      await verify();
    });
    return List.unmodifiable(rows);
  }

  // The vault encrypts values but may expose key names in preferences.
  static String _cycleKey(String owner, String part) =>
      '${sha256.convert(utf8.encode("${_localKey(owner)}.cycle.$part"))}.data';

  Future<void> _clearForecast(String owner) async {
    final flag = _cycleKey(owner, 'forecast');
    await _store.delete(key: flag);
    await _flushLocal();
    if (await _store.read(key: flag) != null) throw StateError('预测关闭失败');
  }

  Future<void> disableForecast(
    String owner,
    int revision, {
    required bool Function() active,
  }) async {
    final scope = receiptScope.value;
    await _change(() async {
      await _verifyOwner(owner, revision);
      if (scope != receiptScope.value || !active()) {
        throw const ApiFailure('session_changed');
      }
      await _clearForecast(owner);
      await _verifyOwner(owner, revision);
      if (scope != receiptScope.value || !active()) {
        throw const ApiFailure('session_changed');
      }
    });
  }

  Future<void> _savePrompt(String owner, String? value) async {
    final key = _cycleKey(owner, 'prompt');
    if (value == null) {
      await _store.delete(key: key);
    } else {
      await _store.write(key: key, value: value);
    }
    await _flushLocal();
    if (await _store.read(key: key) != value) throw StateError('提醒设置未确认');
  }

  Future<String?> cyclePrompt(
    String owner,
    int revision, {
    required bool Function() active,
    String? set,
    ({List<PeriodDates> rows, String days})? snapshot,
  }) async {
    final scope = receiptScope.value;
    String? result;
    await _change(() async {
      Future<void> verify() async {
        await _verifyOwner(owner, revision);
        if (await _store.read(key: '${_localKey(owner)}.entry') !=
                PersonalStage.period.name ||
            revision != sessionRevision.value ||
            scope != receiptScope.value ||
            !active()) {
          throw const ApiFailure('session_changed');
        }
      }

      await verify();
      if (snapshot != null) {
        final periods = await _store.read(key: _periodKey(owner)) ?? '[]';
        final days = await _store.read(key: _cycleKey(owner, 'days')) ?? '{}';
        if (days != snapshot.days ||
            periods !=
                jsonEncode([
                  for (final (a, b) in snapshot.rows) [a, b],
                ])) {
          throw StateError('请重新预览');
        }
      }
      final value = set ?? await _store.read(key: _cycleKey(owner, 'prompt'));
      if (value != null && value.isNotEmpty) {
        if (!RegExp(r'^([01]\d|2[0-3]):[0-5]\d [^\r\n]{1,40}$')
                .hasMatch(value) ||
            value.substring(6).trim().isEmpty) {
          throw const FormatException('请填写时间和名称');
        }
        result = value;
      }
      await verify();
      if (set != null) {
        await _savePrompt(owner, result);
        await verify();
      }
    });
    return result;
  }

  Future<CycleLog> cycleLog(
    String owner,
    int revision, {
    required bool Function() active,
    CycleLog? expected,
    Map<String, List<String>>? days,
    bool? predict,
  }) async {
    final scope = receiptScope.value;
    final replacement = days == null ? null : jsonEncode(days);
    late CycleLog result;
    await _change(() async {
      Future<void> verify() async {
        await _verifyOwner(owner, revision);
        if (await _store.read(key: '${_localKey(owner)}.entry') !=
                PersonalStage.period.name ||
            revision != sessionRevision.value ||
            scope != receiptScope.value ||
            !active()) {
          throw const ApiFailure('session_changed');
        }
      }

      await verify();
      final key = _cycleKey(owner, 'days'), flag = _cycleKey(owner, 'forecast');
      final original = await _store.read(key: key) ?? '{}';
      final enabled = await _store.read(key: flag);
      if (enabled != null && enabled != '1') throw StateError('无法读取预测设置');
      Map<String, List<String>> decode(
        String raw, {
        Set<PeriodDates>? existing,
      }) {
        final data = (jsonDecode(raw) as Map).map(
          (k, v) => MapEntry(k as String, List<String>.unmodifiable(v as List)),
        );
        _validatePeriods([
          for (final d in data.keys) (d, ''),
        ], existing: existing);
        for (final values in data.values) {
          if (values.length != 8 ||
              !const ['', '漏记'].contains(values[6]) ||
              values.last.trim().isEmpty ||
              values.take(7).every((v) => v.trim().isEmpty) ||
              values.any((v) => v.length > 80 || v.trim() != v)) {
            throw const PeriodInputError('请填来源和至少一项观察，每项最多 80 个字符');
          }
          final temp = values[2];
          if (temp.isNotEmpty &&
              !RegExp(r'^\d{1,2}(\.\d{1,2})?$').hasMatch(temp)) {
            throw const PeriodInputError('请用数字记录摄氏度，最多两位小数');
          }
        }
        return data;
      }

      final prior = decode(original);
      final changed = replacement != null || predict != null;
      if (changed &&
          (expected?.raw != original ||
              expected?.predict != (enabled != null) ||
              (replacement != null && predict != null))) {
        throw StateError('请重新核对记录');
      }
      final updated = replacement == null
          ? prior
          : decode(
              replacement,
              existing: {for (final d in prior.keys) (d, '')},
            );
      await verify();
      if (changed) {
        final target = predict == null ? key : flag;
        final value = predict == null
            ? replacement
            : predict
            ? '1'
            : null;
        if (value == null) {
          await _store.delete(key: target);
        } else {
          await _store.write(key: target, value: value);
        }
        await _flushLocal();
        if (await _store.read(key: target) != value) throw StateError('保存未确认');
        await verify();
      }
      result = (
        raw: replacement ?? original,
        days: Map.unmodifiable(updated),
        predict: predict ?? (enabled != null),
      );
    });
    return result;
  }

  static String _periodKey(String owner) =>
      '${sha256.convert(utf8.encode("${_localKey(owner)}.periods"))}.data';

  static String _timerKey(String owner, TimerKind kind) =>
      '${sha256.convert(utf8.encode("${_localKey(owner)}.${kind.name}"))}.data';

  Future<List<PeriodDates>> periods(
    String owner,
    int revision, {
    TimerKind? timer,
    bool history = false,
    List<PeriodDates>? expected,
    List<PeriodDates>? replacement,
    bool Function()? active,
  }) async {
    final scope = receiptScope.value;
    final before = expected?.toList();
    final after = replacement?.toList();
    late List<PeriodDates> result;
    await _change(() async {
      Future<void> verify() async {
        await _verifyOwner(owner, revision);
        if (scope != receiptScope.value || active?.call() == false) {
          throw const ApiFailure('session_changed');
        }
      }

      await verify();
      final prefix = _localKey(owner);
      final entry = await _store.read(key: '$prefix.entry');
      final requiredStage = timer == null
          ? PersonalStage.period
          : PersonalStage.pregnant;
      if (history
          ? (entry != null || after != null)
          : entry != requiredStage.name) {
        throw const ApiFailure('session_changed');
      }
      await verify();
      final key = timer == null ? _periodKey(owner) : _timerKey(owner, timer);
      final validate = timer == null ? _validatePeriods : _validateTimes;
      final raw = await _store.read(key: key);
      final rows = <PeriodDates>[
        if (raw != null)
          for (final row in jsonDecode(raw) as List)
            switch (row) {
              [String start, String end] => (start, end),
              _ => throw StateError('记录格式错误'),
            },
      ];
      await verify();
      final checked = rows.toList();
      try {
        validate(checked);
      } on FormatException {
        throw StateError('记录格式错误');
      }
      if (!listEquals(rows, checked)) throw StateError('记录顺序错误');
      result = rows;
      if (after == null) return;
      if (!listEquals(before, rows)) throw StateError('记录已改变');
      validate(after, existing: rows.toSet());
      final encoded = after.isEmpty
          ? null
          : jsonEncode([
              for (final (start, end) in after) [start, end],
            ]);
      if (encoded == null) {
        await _store.delete(key: key);
      } else {
        await _store.write(key: key, value: encoded);
      }
      await _flushLocal();
      if (await _store.read(key: key) != encoded) throw StateError('无法核对记录');
      result = after;
      await verify();
    });
    return List.unmodifiable(result);
  }

  // Only a session-bound eligibility receipt may be reused offline.
  Future<String?> pickupRule(String owner, {String? save}) async {
    final revision = sessionRevision.value;
    String? value;
    await _change(() async {
      await _verifyOwner(owner, revision);
      final key = '${_localKey(owner)}.pickupRule';
      if (save != null) {
        await _store.write(key: key, value: save.isEmpty ? null : save);
      }
      value = await _store.read(key: key);
      await _verifyOwner(owner, revision);
    });
    return value;
  }

  Future<String?> dailyPlans(
    String owner, {
    DailyPlan? save,
    int? draftRevision,
    Training? training,
    String? original,
    String? expected,
  }) async {
    final revision = sessionRevision.value;
    String? result;
    await _change(() async {
      await _verifyOwner(owner, revision);
      final token = (await _store.read(key: sessionKey))!;
      final receipt = '$_scope.planAdult';
      final binding = sha256.convert(utf8.encode('$token:$owner')).toString();
      if (draftRevision != null &&
          (revision != draftRevision || save?.routine == null)) {
        throw StateError('请重新打开本人计划');
      }
      try {
        final answer = await _api.chatEligibility(token);
        final allowed = answer.owner == owner && answer.eligible;
        await _store.write(key: receipt, value: allowed ? binding : null);
        if (!allowed) throw const ApiFailure('restricted');
      } on ApiFailure catch (e) {
        if (e.code != 'network') {
          await _store.delete(key: receipt);
          rethrow;
        }
        if (await _store.read(key: receipt) != binding) rethrow;
      }
      await _verifyOwner(owner, revision);
      final key = '${_localKey(owner)}.plans';
      result = await _store.read(key: key);
      if (save != null || training != null) {
        if (training != null && (save != null || original == null)) {
          throw const FormatException();
        }
        if (expected != result) throw StateError('计划已变化，请重新打开');
        result = training != null
            ? recordTraining(result, original!, training, DateTime.now())
            : revisePlans(
                result,
                original,
                save!,
                DateTime.now(),
                adopting: draftRevision != null,
              );
        await _verifyOwner(owner, revision);
        if (draftRevision != null && save!.day != planDay(DateTime.now())) {
          throw StateError('草稿已过期，请重新生成');
        }
        await _store.write(key: key, value: result);
        await _flushLocal();
        if (await _store.read(key: key) != result) {
          throw StateError('保存未核实，请重新打开');
        }
      }
      await _verifyOwner(owner, revision);
    });
    return result;
  }

  static String _localKey(String owner) =>
      '$_scope.profile.${sha256.convert(utf8.encode(owner))}';

  Future<Map<String, Map<String, String>>> openedMedicine(
    CabinetKey scope,
    int version,
    int revision,
    bool Function() live, {
    bool received = false,
    String? request,
    Map<String, String>? expected,
    Map<String, String>? replacement,
  }) async {
    final result = <String, Map<String, String>>{};
    await _change(() async {
      final key = _letterKey(scope.actor, 'opened-medicine');
      await _verifyOwner(scope.actor, revision);
      final raw = await _store.read(key: key);
      final book = jsonDecode(raw ?? '{}') as Map<String, dynamic>;
      final rows = book.putIfAbsent(
        jsonEncode([scope.family, received]),
        () => <String, dynamic>{},
      ) as Map<String, dynamic>;
      final board = await authenticatedOwner(
        scope.actor,
        (api, t) =>
            received ? api.medicineViews(scope, t) : api.checkCabinet(scope, t),
      );
      if (!live() ||
          revision != sessionRevision.value ||
          (!received && !board.enabled) ||
          board.version != version) {
        throw const ApiFailure('session_changed');
      }
      final items = received ? board.received.map((v) => v.item) : board.items;
      for (final item in items) {
        result[item.request] = Map<String, String>.from(
          rows[item.request] ?? {},
        );
      }
      if (request != null) {
        if (!result.containsKey(request) ||
            replacement == null ||
            jsonEncode(expected) != jsonEncode(result[request])) {
          throw StateError('核对信息已变化');
        }
        if (received && replacement.keys.any((k) => k != '英文名' && k != '别名')) {
          throw ArgumentError();
        }
        if (received) rows.removeWhere((k, _) => !result.containsKey(k));
        rows[request] = result[request] = replacement;
        await _store.write(key: key, value: jsonEncode(book));
      }
    });
    return result;
  }

  Future<void> _verifyOwner(String owner, int revision) async {
    if (owner.isEmpty ||
        await diaryOwner() != owner ||
        revision != sessionRevision.value) {
      throw const ApiFailure('session_changed');
    }
  }

  Future<LocalProfile> localProfile(String owner) async {
    final revision = sessionRevision.value;
    await _verifyOwner(owner, revision);
    final raw = await _store.read(key: _localKey(owner));
    await _verifyOwner(owner, revision);
    return raw == null ? const LocalProfile() : LocalProfile.decode(raw);
  }

  Future<void> saveLocalProfile(String owner, LocalProfile profile) {
    final revision = sessionRevision.value;
    return _change(() async {
      await _verifyOwner(owner, revision);
      await _store.write(key: _localKey(owner), value: profile.encode());
    });
  }

  Future<Profile> updateProfile(
    String owner,
    Future<Profile> Function(ApiClient, String) operation,
  ) async {
    final result = await authenticatedOwner(owner, operation);
    if (result.yangyangId != owner) throw const ApiFailure('session_changed');
    return result;
  }

  // Keep the request tied to the owner and the same token through sign-out.
  // Only a pending command is kept in secure storage. Never cache balances,
  // review lists or responses. Serialize with account changes and retries.
  Future<PurchaseState> purchase(PurchaseCommand command) async {
    final revision = sessionRevision.value;
    final owner = await diaryOwner();
    if (owner == null) throw const ApiFailure('session_changed');
    late PurchaseState result;
    await _change(() async {
      await _verifyOwner(owner, revision);
      final key = '$_scope.purchase.$owner.${command.grantId}';
      final saved = await _store.read(key: key);
      final pending = saved == null
          ? command
          : PurchaseCommand.fromJson(jsonDecode(saved));
      if (pending.grantId != command.grantId) {
        throw const ApiFailure('session_changed');
      }
      if (saved != null &&
          command.action != 'recover' &&
          pending.requestId != command.requestId) {
        throw const ApiFailure('purchase_pending');
      }
      if (saved == null && command.action == 'recover') {
        throw const ApiFailure('purchase_unavailable');
      }
      if (saved == null && pending.action != 'view') {
        await _store.write(key: key, value: jsonEncode(pending.toJson()));
      }
      if (pending.action != 'view') await _flushLocal();
      try {
        result = await authenticatedOwner(
          owner,
          (api, t) => api.delegatedPurchase(pending, t),
        );
      } on ApiFailure catch (e) {
        if (e.code == 'purchase_unavailable' && pending.action != 'view') {
          await _store.delete(key: key);
          await _flushLocal();
        }
        rethrow;
      }
      if (pending.action != 'view') {
        await _store.delete(key: key);
        await _flushLocal();
      }
    });
    await _verifyOwner(owner, revision);
    return result;
  }

  Future<T> authenticatedOwner<T>(
    String owner,
    Future<T> Function(ApiClient, String) operation,
  ) async {
    final revision = sessionRevision.value;
    final token = await _store.read(key: sessionKey);
    if (token == null) throw const ApiFailure('sign_in_required');
    await _verifyOwner(owner, revision);
    final result = await operation(_api, token);
    await _verifyOwner(owner, revision);
    return result;
  }

  // Only the session-bound account can own a grant. Family and profile
  // identifiers are deliberately absent from this interface.
  Future<PersonalQuota?> personalQuota({bool? ownDevice}) async {
    final revision = sessionRevision.value;
    final owner = await diaryOwner();
    if (owner == null || owner.isEmpty || revision != sessionRevision.value) {
      return null;
    }
    final key = '$_scope.originals.$owner';
    if (ownDevice != null) {
      await _store.write(key: key, value: ownDevice.toString());
    }
    final own = await _store.read(key: key) == 'true';
    if (revision != sessionRevision.value ||
        await diaryOwner() != owner ||
        revision != sessionRevision.value) {
      return null;
    }
    return PersonalQuota(owner, own);
  }

  Future<int?> freeGB() async {
    final revision = sessionRevision.value;
    final owner = await diaryOwner();
    if (owner == null) return null;
    final grant = await authenticated((api, token) => api.freeQuota(token));
    return revision == sessionRevision.value && grant.owner == owner
        ? grant.freeGb
        : null;
  }

  Future<CapacityRequest?> pendingCapacity(String owner) async {
    final raw = await _store.read(key: '$_scope.capacity.$owner');
    if (raw == null) return null;
    final order = CapacityRequest.fromJson(
      jsonDecode(raw) as Map<String, dynamic>,
    );
    if (order.owner != owner) throw StateError('订单账号不匹配');
    return order;
  }

  Future<void> saveCapacity(String owner, CapacityRequest? order) =>
      _store.write(
        key: '$_scope.capacity.$owner',
        value: order == null ? null : jsonEncode(order.toJson()),
      );

  Future<T> authenticated<T>(
    Future<T> Function(ApiClient, String) request,
  ) async {
    final token = await _store.read(key: sessionKey);
    if (token == null) throw const ApiFailure('sign_in_required');
    return request(_api, token);
  }

  // Repositories share the device slot. Serialize mutations across instances.
  static Future<void>? _writes;
  // 同一安装内只投递一份菜名。方向、家庭及名单版本均参与隔离。
  Future<String?> sharedDish(
    String owner,
    String peer, {
    String? publish,
    bool revoke = false,
  }) => _familyNote(owner, peer, 'dish', publish, revoke);

  Future<String?> sharedFreeTime(
    String owner,
    String peer, {
    (String, String)? slot,
    bool revoke = false,
  }) => _familyNote(
    owner,
    peer,
    'freeTime',
    slot == null ? null : freeSlot(slot.$1, slot.$2),
    revoke,
  );

  Future<int?> sharedDuration(
    String owner,
    String peer, {
    int? seconds,
    bool revoke = false,
  }) async {
    final result = await _familyNote(
      owner,
      peer,
      'exerciseDuration',
      seconds == null ? null : readDuration('$seconds').toString(),
      revoke,
    );
    return result == null ? null : readDuration(result);
  }

  Future<String?> trainingInvite(
    String owner,
    String peer, {
    (String, String)? slot,
    bool revoke = false,
  }) async {
    final result = await _familyNote(
      owner,
      peer,
      'training',
      slot == null ? null : freeSlot(slot.$1, slot.$2),
      revoke,
    );
    return result == null ? null : trainingSlot(result);
  }

  Future<String?> sharedCareOrder(
    String owner,
    String peer, {
    List<(String, String, int)>? items,
    bool revoke = false,
  }) async {
    final result = await _familyNote(
      owner,
      peer,
      'careOrder',
      items == null ? null : careOrder(items),
      revoke,
    );
    if (result != null) readCareOrder(result);
    return result;
  }

  Future<String?> _familyNote(
    String owner,
    String peer,
    String channel,
    String? publish,
    bool revoke,
  ) async {
    String? result;
    final revision = sessionRevision.value;
    await _change(() async {
      final families = await authenticatedOwner(
        owner,
        (api, t) => api.myFamilies(t),
      );
      final family = families.items.singleWhere((f) {
        final ids = f.members.map((m) => m.profile.yangyangId).toSet();
        return peer != owner && ids.contains(owner) && ids.contains(peer);
      });
      final outbound = publish != null || revoke;
      final scope = jsonEncode([
        family.familyId,
        family.rosterVersion,
        if (outbound) ...[owner, peer] else ...[peer, owner],
      ]);
      final key = '$_scope.$channel.${sha256.convert(utf8.encode(scope))}';
      if (revision != sessionRevision.value || await diaryOwner() != owner) {
        throw StateError('session');
      }
      if (revoke) {
        await _store.delete(key: key);
      } else if (publish != null) {
        if (publish.trim().isEmpty ||
            publish.length >
                (channel == 'careOrder'
                    ? 1600
                    : channel == 'shortlistOffer'
                    ? 256
                    : 80) ||
            publish.contains('\n')) {
          throw const FormatException();
        }
        await _store.write(key: key, value: publish);
      } else {
        result = await _store.read(key: key);
      }
    });
    if (revision != sessionRevision.value) throw StateError('session');
    return result;
  }

  Future<void> _change(Future<void> Function() work) {
    final next = (_writes ?? Future<void>.value()).then((_) => work());
    final tail = next.catchError((Object _) {});
    _writes = tail;
    tail.then((_) {
      if (identical(_writes, tail)) _writes = null;
    });
    return next;
  }

  static String photoPrefix(String token) =>
      '$_scope.photos.${sha256.convert(utf8.encode(token))}';
  Future<void> _clearPhotos() async {
    final token = await _store.read(key: sessionKey);
    if (token == null) return;
    final prefix = photoPrefix(token);
    if (await _store.read(key: prefix) == null &&
        await _store.read(key: '$prefix.video') == null) {
      return;
    }
    for (final k in (await _store.readAll()).keys.where(
      (k) => k.startsWith('$prefix.'),
    )) {
      if (k.startsWith('$prefix.video.')) await pruneVideos(k, {});
      await _store.delete(key: k);
    }
    await _store.delete(key: prefix);
  }

  String _groupKey(String payer, String code) =>
      '$_scope.group.v1.${sha256.convert(utf8.encode(jsonEncode([payer, code])))}';

  // One slot per original expense. Never serialize a Posting into a share.
  Future<String?> groupPurchase(
    String owner,
    String peer,
    String code, {
    GroupPurchase? publish,
    bool revoke = false,
  }) async {
    final revision = sessionRevision.value;
    final scope = receiptScope.value;
    if (!RegExp(r'^[0-9a-f]{12}$').hasMatch(code) ||
        publish != null && revoke) {
      throw const FormatException();
    }
    String? result;
    await _change(() async {
      Future<void> verify() async {
        await _verifyOwner(owner, revision);
        if (scope != receiptScope.value) throw StateError('scope');
      }

      await verify();
      final payer = publish != null || revoke ? owner : peer;
      String digest(List<Object> values) =>
          sha256.convert(utf8.encode(jsonEncode(values))).toString();
      final key = _groupKey(payer, code);
      if (revoke) {
        await _store.delete(key: key);
        await _flushLocal();
        return;
      }
      final families = await authenticatedOwner(
        owner,
        (api, t) => api.myFamilies(t),
      );
      final rosters = await authenticatedOwner(
        owner,
        (api, t) => api.myRosters(t),
      );
      // The existing relationship authorizes contact only. Each side
      // separately proves management of a home outside that relationship.
      final bridge = families.items.singleWhere(
        (f) =>
            owner != peer &&
            f.members.any(
              (m) => m.profile.yangyangId == owner && m.relation == 'me',
            ) &&
            f.members.any(
              (m) =>
                  m.profile.yangyangId == peer &&
                  const {'partner', 'elder', 'parent'}.contains(m.relation),
            ),
      );
      final home = rosters.items.singleWhere(
        (r) => r.founder && r.familyId != bridge.familyId,
      );
      families.items.singleWhere(
        (f) =>
            f.familyId == home.familyId &&
            f.rosterVersion == home.rosterVersion &&
            f.members.any(
              (m) => m.profile.yangyangId == owner && m.relation == 'me',
            ) &&
            !f.members.any((m) => m.profile.yangyangId == peer),
      );
      final homeHash = digest([home.familyId]);
      final binding = digest([
        bridge.familyId,
        bridge.rosterVersion,
        payer,
        publish == null ? owner : peer,
        code,
      ]);
      final existing = await _store.read(key: key);
      await verify();
      if (publish == null) {
        if (existing != null && existing.startsWith('$binding:')) {
          final parts = existing.split(':');
          if (parts.length != 3 ||
              !RegExp(r'^[0-9a-f]{64}$').hasMatch(parts[1]) ||
              parts[1] == homeHash) {
            throw StateError('homes');
          }
          result = GroupPurchase.read(parts.last).payload;
        }
        return;
      }
      if (await _store.read(key: '$_scope.ledger.v1.$owner.pending') != null) {
        throw StateError('pending');
      }
      final ledger = Ledger(await _store.read(key: '$_scope.ledger.v1.$owner'));
      final source = ledger.purchaseExpenses.singleWhere(
        (r) => purchaseCode(r.id) == code,
      );
      final value = '$binding:$homeHash:${publish.payload}';
      if (source.cents != publish.paid ||
          existing != null && existing != value) {
        throw StateError('conflict');
      }
      await verify();
      if (existing == null) await _store.write(key: key, value: value);
      await _flushLocal();
    });
    await _verifyOwner(owner, revision);
    if (scope != receiptScope.value) throw StateError('scope');
    return result;
  }

  Future<String?> sharedOffer(
    String owner,
    String peer, {
    Offer? offer,
    bool revoke = false,
  }) async {
    final raw = await _familyNote(
      owner,
      peer,
      'shortlistOffer',
      offer?.payload,
      revoke,
    );
    return raw == null ? null : readOffer(raw);
  }

  static String shortlistKey(String owner) =>
      '$_scope.shortlist.v1.${sha256.convert(utf8.encode(owner))}';

  Future<String?> readShortlist(String owner, int revision) async {
    await _verifyOwner(owner, revision);
    final raw = await _store.read(key: shortlistKey(owner));
    await _verifyOwner(owner, revision);
    return raw;
  }

  Future<void> writeShortlist(
    String owner,
    int revision,
    String raw, {
    required String? expected,
  }) => _change(() async {
    await _verifyOwner(owner, revision);
    final current = await _store.read(key: shortlistKey(owner));
    // 写入成功后回执丢失，完全相同的重试只核对，不重复落盘。
    if (current == raw) return _verifyOwner(owner, revision);
    if (current != expected) {
      throw StateError('清单已更新，请刷新');
    }
    await _verifyOwner(owner, revision);
    await _store.write(key: shortlistKey(owner), value: raw);
  });

  static String strollersKey(String owner) =>
      '$_scope.strollers.v1.${sha256.convert(utf8.encode(owner))}';

  Future<String?> readStrollers(String owner, int revision) async {
    await _verifyOwner(owner, revision);
    final raw = await _store.read(key: strollersKey(owner));
    await _verifyOwner(owner, revision);
    return raw;
  }

  Future<void> writeStrollers(
    String owner,
    int revision,
    String raw, {
    required String? expected,
  }) => _change(() async {
    await _verifyOwner(owner, revision);
    final current = await _store.read(key: strollersKey(owner));
    // 写入成功后回执丢失，完全相同的重试只核对，不重复落盘。
    if (current == raw) return _verifyOwner(owner, revision);
    if (current != expected) {
      throw StateError('评价已更新，请重新打开');
    }
    await _verifyOwner(owner, revision);
    await _store.write(key: strollersKey(owner), value: raw);
  });

  static String formulaLabelsKey(String owner) =>
      '$_scope.formulaLabels.v1.${sha256.convert(utf8.encode(owner))}';

  Future<String?> readFormulaLabels(String owner, int revision) async {
    await _verifyOwner(owner, revision);
    final raw = await _store.read(key: formulaLabelsKey(owner));
    await _verifyOwner(owner, revision);
    return raw;
  }

  Future<void> writeFormulaLabels(
    String owner,
    int revision,
    String raw, {
    required String? expected,
  }) => _change(() async {
    await _verifyOwner(owner, revision);
    final current = await _store.read(key: formulaLabelsKey(owner));
    // 写入成功后回执丢失，完全相同的重试只核对，不重复落盘。
    if (current == raw) return _verifyOwner(owner, revision);
    if (current != expected) {
      throw StateError('信息卡已更新，请重新打开');
    }
    await _verifyOwner(owner, revision);
    await _store.write(key: formulaLabelsKey(owner), value: raw);
  });

  static String cardAlertKey(String owner) =>
      '$_scope.cards.v1.${sha256.convert(utf8.encode(owner))}';

  Future<String?> readCardAlerts(String owner, int revision) async {
    await _verifyOwner(owner, revision);
    final raw = await _store.read(key: cardAlertKey(owner));
    await _verifyOwner(owner, revision);
    return raw;
  }

  Future<void> writeCardAlerts(
    String owner,
    int revision,
    String raw, {
    required String? expected,
  }) => _change(() async {
    await _verifyOwner(owner, revision);
    if (await _store.read(key: cardAlertKey(owner)) != expected) {
      throw StateError('卡包已更新，请刷新');
    }
    await _verifyOwner(owner, revision);
    await _store.write(key: cardAlertKey(owner), value: raw);
  });

  static Future<void> clearSessionAlarms() async {
    for (final method in ['clearCourses', 'clearAppointment', 'clearCards']) {
      try {
        await const MethodChannel('yangyang/reminders')
            .invokeMethod<void>(method);
      } catch (_) {
        // One unavailable native handler must not prevent the other cleanups.
      }
    }
  }

  Future<void> _clear(
    int revision, {
    String? clearChatFor,
    bool closed = false,
  }) => _change(() async {
    var detached = false;
    try {
      if (revision != sessionRevision.value) return;
      final owner = closed ? clearChatFor : null;
      await _clearPhotos();
      await _store.delete(key: sessionKey);
      sessionRevision.value++;
      detached = true;
      if (Platform.isIOS || Platform.isAndroid) {
        await clearSessionAlarms();
      }
      await _store.delete(key: bindingKey);
      if (owner != null) {
        final digest = sha256.convert(utf8.encode(owner)).toString();
        for (final k in (await _store.readAll()).keys.where(
          (k) =>
              k.startsWith('$_scope.purchase.$owner.') ||
              (k.startsWith('$_scope.savingPair.') && k.contains('.$digest.')),
        )) {
          await _store.delete(key: k);
        }
        await _store.delete(key: '$_scope.ledger.v1.$owner.pending');
        await _store.delete(key: '$_scope.ledger.v1.$owner');
        await _store.delete(key: '$_scope.hideAmounts.$owner');
        await _store.delete(key: cardAlertKey(owner));
        await _store.delete(key: _letterKey(owner, 'prompt'));
        await _store.delete(key: _letterKey(owner, 'reviews'));
        await _store.delete(key: _letterKey(owner, 'review-draft'));
        await _store.delete(key: _letterKey(owner, 'sharing-note'));
        await _store.delete(key: _letterKey(owner, 'letters'));
        await _store.delete(key: _letterKey(owner, 'custom-events'));
        await _store.delete(key: _letterKey(owner, 'feeding-drafts'));
        await _store.delete(key: _letterKey(owner, 'milk-drafts'));
        await _store.delete(key: _letterKey(owner, 'opened-medicine'));
        await _store.delete(key: _letterKey(owner, 'medication'));
        await _store.delete(key: _letterKey(owner, 'bowel-drafts'));
        await _store.delete(key: _letterKey(owner, 'sleep-drafts'));
        await _store.delete(key: _letterKey(owner, 'personal-links'));
        await _store.delete(key: _letterKey(owner, 'home-choices'));
        await _store.delete(key: _letterKey(owner, 'first-moments'));
        await _store.delete(key: _letterKey(owner, 'birth-stories'));
        await _store.delete(key: _letterKey(owner, 'checks'));
        await _store.delete(key: _letterKey(owner, 'preparation'));
        await _store.delete(key: _letterKey(owner, 'reports'));
        await _store.delete(key: _letterKey(owner, 'week-guide'));
        await _store.delete(key: _letterKey(owner, 'health-calendar'));
        await _store.delete(key: _letterKey(owner, 'system-samples'));
        await _store.delete(key: _epochKey(owner));
        await _store.delete(key: _periodKey(owner));
        for (final part in ['days', 'forecast', 'prompt']) {
          await _store.delete(key: _cycleKey(owner, part));
        }
        for (final kind in TimerKind.values) {
          await _store.delete(key: _timerKey(owner, kind));
        }
        await _store.delete(key: '${_localKey(owner)}.entry');
        await _store.delete(key: '${_localKey(owner)}.receipts');
        await _store.delete(key: '${_localKey(owner)}.pickupRule');
        await _flushLocal();
        await _store.delete(key: _localKey(owner));
      }
    } finally {
      try {
        if (closed && clearChatFor != null) {
          final prefix = _dayPrefix(clearChatFor);
          for (final key
              in (await _store.readAll()).keys
                  .where((key) => key.startsWith(prefix))
                  .toList()) {
            await _store.delete(key: key);
          }
        }
      } finally {
        // A delayed closure receipt belongs to the submitting account only.
        try {
          if (clearChatFor != null) await ChatVault.eraseFor(clearChatFor);
        } finally {
          // Never let a note storage failure skip existing account cleanup.
          if (detached) await _clearNotes();
        }
      }
    }
  });

  Future<Profile?> restore() async {
    final revision = sessionRevision.value;
    final token = await _store.read(key: sessionKey);
    if (token == null) return null;
    try {
      final profile = await _api.myProfile(token);
      await _change(() async {
        if (revision == sessionRevision.value) await _bind(token, profile);
      });
      return revision == sessionRevision.value ? profile : null;
    } on ApiFailure catch (e) {
      if (e.code != 'sign_in_required') rethrow;
      await _clear(revision);
      return null;
    }
  }

  String get _device =>
      defaultTargetPlatform == TargetPlatform.iOS ? 'ios' : 'android';

  Future<({Profile profile, bool created})> login(
    String phone,
    String password,
  ) async {
    final session = await _api.login(
      PasswordLogin(phone: phone, password: password, device: _device),
    );
    return saveSession(session);
  }

  Future<({Profile profile, bool created})> register(
    String phone,
    String password,
    String nickname,
  ) async {
    final session = await _api.register(
      Registration(
        phone: phone,
        password: password,
        nickname: nickname.trim(),
        device: _device,
      ),
    );
    return saveSession(session);
  }

  Future<BindingItem> preview(String code, String nickname) =>
      _api.previewBinding(CodeCheck(code: code, nickname: nickname));
  Future<BindingItem> accept(AcceptBinding body) => _api.acceptBinding(body);
  Future<({Profile profile, bool created})> saveSession(SignIn session) async {
    if (session.token.trim().isEmpty ||
        !RegExp(r'^YY[0-9]{10}$').hasMatch(session.profile.yangyangId)) {
      throw const ApiFailure('service_error');
    }
    try {
      await _change(() async {
        await _clearPhotos();
        await _clearNotes();
        await _bind(session.token, session.profile);
        await _store.write(key: sessionKey, value: session.token);
        sessionRevision.value++;
        if (Platform.isIOS || Platform.isAndroid) {
          await clearSessionAlarms();
        }
      });
    } catch (_) {
      await _api.signOut(session.token);
      rethrow;
    }
    return (profile: session.profile, created: session.created);
  }

  Future<Receipt> decideClosure(Decision decision) async {
    final revision = sessionRevision.value;
    final token = await _store.read(key: sessionKey);
    if (token == null || revision != sessionRevision.value) {
      throw const ApiFailure('sign_in_required');
    }
    final owner = await diaryOwner();
    if (revision != sessionRevision.value) {
      throw const ApiFailure('session_changed');
    }
    try {
      final receipt = await _api.closureDecision(decision, token);
      if (receipt.submitted) {
        await _clear(revision, closed: true, clearChatFor: owner);
      }
      if (sessionRevision.value != revision + (receipt.submitted ? 1 : 0) ||
          (receipt.submitted && await _store.read(key: sessionKey) != null)) {
        throw const ApiFailure('session_changed');
      }
      return receipt;
    } on ApiFailure catch (error) {
      if (decision.confirmed &&
          {
            'network',
            'service_error',
            'sign_in_required',
          }.contains(error.code)) {
        await _clear(revision, clearChatFor: owner);
      }
      rethrow;
    }
  }

  Future<void> signOut() async {
    final revision = sessionRevision.value;
    final token = await _store.read(key: sessionKey);
    if (token == null || revision != sessionRevision.value) return;
    try {
      await _api.signOut(token);
    } on ApiFailure catch (e) {
      if (e.code != 'sign_in_required') rethrow;
    }
    await _clear(revision);
  }
}

class PersonalQuota {
  const PersonalQuota(this.owner, this.ownDevice);
  final String owner;
  final bool ownDevice;
}

class SleepDraft {
  const SleepDraft(this.request, this.sleepId, [this.resumed]);
  final String? resumed;
  final SleepRequest request;
  final String? sleepId;
  String get requestId => request.requestId;
  String get occurred => request.occurred;
}

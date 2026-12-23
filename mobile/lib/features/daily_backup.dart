part of 'reminders.dart';

Future<({BackupPlan plan, SourceManifest manifest})> buildBackup(
  String owner,
  String label,
  String? grant,
  LifeBoard fresh,
  Map<String, String> choices,
  Future<bool> Function() valid, {
  bool automatic = false,
}) async {
  final manifest = SourceManifest();
  final items = <Map<String, dynamic>>[];
  if (grant != null) {
    for (final item in familyTexts(owner, grant, fresh)) {
      final version = fresh.items
          .where((e) => !e.incoming && e.family == label && e.record == item.id)
          .map((e) => e.version)
          .reduce((a, b) => a > b ? a : b);
      manifest.family(item.id, item.body, version);
      items.add({'id': item.id, 'body': item.body, 'version': version});
    }
  } else {
    final missing = <String>[];
    for (final r in await diaryRows(owner, checkpoint: true)) {
      if (!personalEligible(owner, r)) continue;
      if (!dailyMediaAllowed(r, choices) &&
          (automatic ||
              choices['照片'] == '自有设备' &&
                  (r['photo'] != null ||
                      r['photoHash'] != null ||
                      r['kind'] == '影像') ||
              choices['视频'] == '自有设备' &&
                  (r['video'] != null || r['videoBytes'] != null))) {
        continue;
      }
      try {
        r['version'] ??= 0;
        manifest.personal(r);
      } on FormatException {
        missing.add('第${items.length + 1}篇 · 记录或原件清单不完整');
        continue;
      }
      final item = {
        for (final k in [
          'id',
          'kind',
          'body',
          'time',
          'occurredAt',
          'subject',
          'date',
          'shopping',
          'temperature',
          'cents',
          'starts',
          'version',
          'videoBytes',
          'video',
          'photoHash',
        ])
          if (r.containsKey(k)) k: r[k],
      };
      if (r['photo'] != null || r['photoHash'] != null || r['kind'] == '影像') {
        if (mediaDestination(choices, '照片') != '云') {
          missing.add('第${items.length + 1}篇 · 照片未选择模拟云，未上传');
        } else {
          try {
            final photo = r['photo'];
            if (photo is! String ||
                r['photoHash'] != null &&
                    sha256.convert(utf8.encode(photo)).toString() !=
                        r['photoHash']) {
              throw const FormatException();
            }
            (await decodePhoto(base64Decode(photo), preview: true)).dispose();
            item['photo'] = photo;
            item['photoHash'] = sha256.convert(utf8.encode(photo)).toString();
          } catch (_) {
            missing.add('第${items.length + 1}篇 · 照片缺失、损坏或摘要不符');
          }
        }
      }
      if (r['video'] != null || r['videoBytes'] != null) {
        if (mediaDestination(choices, '视频') != '云') {
          missing.add('第${items.length + 1}篇 · 视频未选择模拟云，未上传');
        }
      }
      items.add(item);
    }
    if (missing.isNotEmpty) throw MissingOriginals(missing);
  }
  if (automatic && items.isEmpty) throw const _Wait('暂无可传内容，请核对逐篇选择与原件位置');
  if (items.isEmpty || !await valid()) {
    throw StateError('scope');
  }
  return (
    manifest: manifest,
    plan: BackupPlan(
      owner,
      label,
      items,
      (row, emit) => backupClip(owner, row, emit),
    ),
  );
}

const dailyChannel = MethodChannel('yangyang/daily');

Future<String> _dailyKey(IdentityRepository repo, String owner) async {
  final binding = await vault.read(key: IdentityRepository.bindingKey);
  if (binding == null || await repo.diaryOwner() != owner) {
    throw StateError('account');
  }
  return 'daily.${sha256.convert(utf8.encode(binding))}';
}

Future<Map<String, dynamic>> _readDaily(String key) async =>
    jsonDecode(await vault.read(key: key) ?? '{}') as Map<String, dynamic>;
Future<void> _saveDaily(String key, Map<String, dynamic> data) =>
    vault.write(key: key, value: jsonEncode(data));

class _Wait implements Exception {
  const _Wait(this.reason);
  final String reason;
}

Future<Directory> _directory() async {
  final path = await const MethodChannel('yangyang/epoch')
      .invokeMethod<String>('diaryDirectory');
  if (path == null || path.isEmpty) throw StateError('directory');
  return Directory(path);
}

class DailyRunner {
  static Future<bool>? _running;
  static Future<bool> check({bool force = false}) =>
      _running ??= _run(force).whenComplete(() => _running = null);
  static Future<bool> _run(bool force) async {
    final transport = Transport();
    final repo = IdentityRepository(ApiClient(transport), vault);
    bool acquired = false;
    try {
      final owner = await repo.diaryOwner();
      if (owner == null) return true;
      final key = await _dailyKey(repo, owner);
      final settings = await _readDaily(key);
      if (settings.isEmpty) return true;
      // Force-stop can discard an OS request while secure preferences survive.
      try {
        if (await dailyChannel.invokeMethod<bool>('pending') != true) {
          await dailyChannel.invokeMethod<void>('schedule', true);
        }
      } on PlatformException {
        // Foreground recovery remains available. The UI queries OS state.
      }
      acquired = await dailyChannel.invokeMethod<bool>('claim') == true;
      if (!acquired) return false;
      bool complete = true;
      for (final entry in settings.entries) {
        final job = entry.value as Map<String, dynamic>;
        final state = await _readDaily(job['id']);
        final day = DateTime.now().toString().substring(0, 10);
        if (!force && state['day'] == day && state['pending'] != true) continue;
        state['day'] = day;
        state['pending'] = true;
        state['reason'] = '检查中断，等待续传';
        await _saveDaily(job['id'], state);
        try {
          await _copy(repo, owner, key, entry.key, job, state);
          state['pending'] = false;
        } on _Wait catch (e) {
          state['reason'] = e.reason;
        } on ApiFailure catch (e) {
          state['reason'] = switch (e.code) {
            'network' => '服务不可达，等待重连',
            'backup_capacity' => '超出副本容量',
            _ => '服务拒绝或授权失效 · ${e.code}',
          };
        } on MissingOriginals catch (e) {
          state['reason'] = e.reasons.join('，');
        } on ArchiveTooLarge catch (e) {
          state['reason'] = e.message;
        } on FileSystemException {
          state['reason'] = '暂存不可用，请检查空间';
        } on FormatException {
          state['reason'] = '副本或原件校验失败';
        } catch (_) {
          state['reason'] = '授权、原件或范围已变化，请重新核对';
        }
        if (state['pending'] == true) complete = false;
        if ((await _readDaily(key))[entry.key]?['id'] == job['id']) {
          await _saveDaily(job['id'], state);
        }
      }
      return complete;
    } catch (_) {
      return false;
    } finally {
      transport.close();
      if (acquired) await dailyChannel.invokeMethod<void>('release');
    }
  }

  static Future<void> _copy(
    IdentityRepository repo,
    String owner,
    String key,
    String scope,
    Map<String, dynamic> job,
    Map<String, dynamic> state,
  ) async {
    final option = job['grant'] as String? ?? '个人';
    final personal = scope == '个人';
    final id = job['id'] as String;
    String pref(String item) =>
        '${IdentityRepository.sessionKey}.scope.$owner.$item';
    Future<void> guard() async {
      final live = (await _readDaily(key))[scope];
      if (await _dailyKey(repo, owner) != key ||
          live?['id'] != id ||
          await vault.read(key: pref(option)) != '1') {
        throw const _Wait('已取消、范围关闭或授权失效');
      }
      final network = await dailyChannel.invokeMethod<String>('network');
      if (network != 'wifi' && network != 'other') throw const _Wait('等待联网');
      if (network != 'wifi' && live['wifi'] == true) {
        throw const _Wait('等待 Wi-Fi');
      }
    }

    Future<({BackupPlan plan, SourceManifest manifest})> snapshot() async {
      await guard();
      final fresh = await repo.authenticated((a, t) => a.lifeBoard(t));
      if (fresh.scopes.any((s) => s.account != owner) ||
          !personal &&
              !fresh.scopes.any(
                (s) => s.family == scope && s.enabled && grantKey(s) == option,
              )) {
        throw const _Wait('家庭授权已变，请关闭后重新选择');
      }
      final choices = {
        for (final kind in ['照片', '视频'])
          kind: await vault.read(key: pref(kind)) ?? '',
      };
      return buildBackup(owner, scope, job['grant'], fresh, choices, () async {
        await guard();
        return true;
      }, automatic: true);
    }

    final source = await snapshot();
    final plan = source.plan;
    Future<bool> current() async => (await snapshot()).plan.stamp == plan.stamp;
    final code = personal ? job['code'] as String : '';
    if (personal && base64Url.decode(code).length != 32) {
      throw const _Wait('请重新确认密钥');
    }
    final info = await transferArchive(
      owner,
      scope,
      code,
      plan.length,
      plan.write,
      (r) async {
        if (r.action == 'put' || r.action == 'commit') {
          if (!await current()) throw const _Wait('内容变化，等待重新检查');
        }
        await guard();
        return repo.authenticated((a, t) => a.backupBlock(r, t));
      },
      current,
      resume: ResumeFile(await _directory(), state['ticket'], (ticket) async {
        await guard();
        state['ticket'] = ticket;
        await _saveDaily(id, state);
      }),
    );
    state['success'] = DateTime.now().toString().substring(0, 16);
    await vault.write(
      key: '$key.checked.${info.archive}',
      value: state['success'],
    );
    state['reason'] =
        '${source.manifest.counts} · 编号 ${info.archive} · 读回一致，异机待核验';
    state['reference'] = source.manifest.code(info.archive, owner, scope);
  }
}

void startDailyChecks() {
  dailyChannel.setMethodCallHandler((call) async => DailyRunner.check());
  AppLifecycleListener(onResume: () => unawaited(DailyRunner.check()));
  unawaited(DailyRunner.check());
}

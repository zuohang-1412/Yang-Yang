part of 'reminders.dart';

class DailyControls extends StatefulWidget {
  const DailyControls({
    super.key,
    required this.repo,
    required this.owner,
    required this.board,
    required this.choices,
  });
  final IdentityRepository repo;
  final String owner;
  final LifeBoard? board;
  final Map<String, String> choices;
  @override
  State<DailyControls> createState() => _DailyControlsState();
}

class _DailyControlsState extends State<DailyControls>
    with WidgetsBindingObserver {
  Map<String, dynamic> jobs = {}, reports = {};
  bool wifi = false, hidden = false, busy = false;
  String? code;
  String typed = '', error = '';
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      setState(reset);
    } else {
      load();
    }
  }

  void reset() {
    code = null;
    typed = '';
    hidden = false;
  }

  Future<String> keyForOwner() => _dailyKey(widget.repo, widget.owner);
  bool scheduled = false;
  Future<void> load() async {
    try {
      final data = await _readDaily(await keyForOwner());
      final pending =
          data.isNotEmpty &&
          await dailyChannel.invokeMethod<bool>('pending') == true;
      final results = {
        for (final entry in data.entries)
          entry.key: await _readDaily(entry.value['id']),
      };
      if (mounted) {
        setState(() {
          scheduled = pending;
          jobs = data;
          reports = results;
        });
      }
    } catch (_) {
      if (mounted) setState(() => error = '请解锁并重新核对账号');
    }
  }

  Future<void> change(
    String scope, {
    String? grant,
    bool cancel = false,
    bool toggle = false,
  }) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = '';
    });
    try {
      final key = await keyForOwner();
      final settings = await _readDaily(key);
      final old = settings[scope];
      if (cancel) {
        settings.remove(scope);
      } else if (toggle) {
        old['wifi'] = !old['wifi'];
      } else {
        if (scope == '个人' && (code == null || typed != code)) {
          error = '密钥不一致';
          return;
        }
        if (old != null) return;
        settings[scope] = {
          'id': 'daily-${recoveryCode()}',
          'grant': grant,
          'wifi': wifi,
          if (scope == '个人') 'code': code!,
        };
      }
      if (key != await keyForOwner()) return;
      await _saveDaily(key, settings);
      reset();
      if (cancel && old != null) {
        final state = await _readDaily(old['id']);
        await vault.delete(key: old['id']);
        await ResumeFile(
          await _directory(),
          state['ticket'],
          (_) async {},
        ).discard();
      }
      try {
        await dailyChannel.invokeMethod<void>('schedule', settings.isNotEmpty);
      } on PlatformException {
        error = settings.isEmpty ? '已关闭上传，系统任务待清理' : '自动备份已开启，系统调度不可用，前台补查仍有效';
      }
      await load();
      if (!cancel) unawaited(retry());
    } catch (_) {
      error = '未能完成设置或调度，请重新核对';
    } finally {
      await load();
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> retry() async {
    await DailyRunner.check(force: true);
    await load();
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      const Text('自动备份 · 每日检查一次，系统可能延后。仅上传选中的授权内容，含未选云端原件的记录整篇跳过。自有设备仅手动复制。'),
      if (jobs.isNotEmpty)
        Text(scheduled ? '已开启 · 系统任务已登记' : '已开启 · 系统任务未登记，仅前台补查'),
      for (final scope in jobs.keys) ...[
        Text(
          '$scope · ${reports[scope]?['reason'] ?? '等待检查'}\n最近读回成功 ${reports[scope]?['success'] ?? '暂无'}',
        ),
        if (reports[scope]?['reference'] != null)
          Text('上次源清单核对码 ${reports[scope]['reference']}'),
        SwitchListTile(
          title: Text('$scope · 仅 Wi-Fi'),
          value: jobs[scope]['wifi'],
          onChanged: (_) => change(scope, toggle: true),
        ),
        TextButton(
          onPressed: () => change(scope, cancel: true),
          child: Text('取消$scope自动备份'),
        ),
      ],
      if (jobs.isNotEmpty)
        TextButton(onPressed: retry, child: const Text('重新核对并续传')),
      if (widget.board != null) ...[
        SwitchListTile(
          title: const Text('新任务仅 Wi-Fi'),
          value: wifi,
          onChanged: (v) => setState(() => wifi = v),
        ),
        if (widget.choices['个人'] == '1' && !jobs.containsKey('个人'))
          if (code == null)
            TextButton(
              onPressed: busy
                  ? null
                  : () => setState(() => code = recoveryCode()),
              child: const Text('开启个人自动备份'),
            )
          else ...[
            const Text('请离线抄录恢复密钥，丢失无法仅凭账号恢复。确认后密钥保存在本机安全存储，用于后续端到端加密。'),
            if (!hidden) ...[
              Text(code!, key: const ValueKey('daily-code')),
              TextButton(
                onPressed: () => setState(() => hidden = true),
                child: const Text('已抄录自动备份密钥'),
              ),
            ] else ...[
              TextField(
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                onChanged: (v) => typed = v,
                decoration: const InputDecoration(labelText: '再次输入自动备份密钥'),
              ),
              TextButton(
                onPressed: () => change('个人'),
                child: const Text('确认开启每日检查'),
              ),
            ],
            TextButton(
              onPressed: () => setState(reset),
              child: const Text('放弃开启'),
            ),
          ],
        for (final s in widget.board!.scopes)
          if (s.enabled &&
              widget.choices[grantKey(s)] == '1' &&
              !jobs.containsKey(s.family))
            TextButton(
              onPressed: busy
                  ? null
                  : () => change(s.family, grant: grantKey(s)),
              child: Text('开启家庭自动备份 · ${s.family}'),
            ),
      ],
      if (error.isNotEmpty) Text(error),
    ],
  );
}

import 'originals.dart';

import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'package:material_ui/material_ui.dart';

import '../api/client.g.dart';
import 'backup_copy.dart';
import 'backup_scope.dart';
import 'diary_store.dart';
import 'identity/data/identity_repository.dart';

class RestoreButton extends StatefulWidget {
  const RestoreButton({
    super.key,
    required this.info,
    required this.owner,
    required this.repo,
    required this.active,
  });
  final BackupInfo info;
  final String owner;
  final IdentityRepository repo;
  final bool Function() active;
  @override
  State<RestoreButton> createState() => _RestoreState();
}

class _RestoreState extends State<RestoreButton> with WidgetsBindingObserver {
  final keyField = TextEditingController();
  final transfer = TextEditingController();
  bool remote = false;
  int epoch = 0;
  bool opened = false, busy = false;
  String result = '';
  RestoreReport? report;
  List<String> videos = [];
  String? grant;
  List<String> refs = [];
  bool get personal => widget.info.scope == '个人';
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    transfer.dispose();
    keyField.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) reset();
  }

  void reset([String message = '']) {
    epoch++;
    transfer.clear();
    remote = false;
    keyField.clear();
    setState(() {
      opened = false;
      busy = false;
      videos = [];
      report = null;
      grant = null;
      refs = [];
      result = message;
    });
  }

  Future<void> run(bool apply, {bool send = false}) async {
    final pairingCode = transfer.text.trim().toLowerCase();
    if (send && !RegExp(r'^[a-f0-9]{16}$').hasMatch(pairingCode)) {
      setState(() => result = '请输入目标设备显示的 16 位核对码');
      return;
    }
    final turn = ++epoch;
    final owner = widget.owner, info = widget.info, repo = widget.repo;
    bool valid() => mounted && epoch == turn && widget.active();
    setState(() {
      busy = true;
      result = '';
    });
    Future<bool> authorized() async {
      if (!valid() || await repo.diaryOwner() != owner) return false;
      final index = await repo.authenticated((a, t) => a.backupIndex(t));
      return valid() &&
          index.entries.any(
            (e) =>
                e.archive == info.archive &&
                e.scope == info.scope &&
                e.digest == info.digest &&
                e.total == info.total &&
                (info.verifiedAt == 0 || e.verifiedAt == info.verifiedAt),
          );
    }

    try {
      if (!await authorized()) throw StateError('scope');
      final decoded = <dynamic>[];
      final sink = utf8.decoder
          .fuse(json.decoder)
          .startChunkedConversion(
            ChunkedConversionSink.withCallback(decoded.addAll),
          );
      await verifyArchive(info, owner, keyField.text.trim(), (r) {
        if (!valid()) throw StateError('cancel');
        return repo.authenticated((a, t) => a.backupBlock(r, t));
      }, inspect: sink.add);
      sink.close();
      final doc = decoded.single as Map<String, dynamic>;
      final items = (doc['items'] as List).cast<Map<String, dynamic>>();
      if (!valid() ||
          doc['owner'] != owner ||
          doc['scope'] != info.scope ||
          items.isEmpty) {
        throw const FormatException();
      }
      if (personal) {
        final keys =
            (items
                    .map(
                      (row) => sha256
                          .convert(
                            utf8.encode(
                              jsonEncode(['restore', owner, row['id']]),
                            ),
                          )
                          .toString(),
                    )
                    .toList()
                  ..sort())
                .join(',');
        Future<RestoreState> check(String action, [String code = '']) =>
            repo.authenticated(
              (a, t) => a.restoreCheck(
                RestoreCheck(
                  archive: info.archive,
                  action: action,
                  code: code,
                  keys: keys,
                ),
                t,
              ),
            );
        final local = (await check('local')).ready;
        if (!valid() || apply && !send && local == remote) {
          throw StateError('authority');
        }
        remote = !local;
        bool claimed = local;
        Future<bool> acquire(Future<void> Function() prepare) async {
          final ticket = (await check('request')).code;
          bool consumed = false;
          try {
            if (!valid()) return false;
            setState(() => result = '请在原设备打开同一副本，核对后输入此码 · $ticket（两分钟内有效）');
            for (int i = 0; i < 120 && valid(); i++) {
              await Future<void>.delayed(const Duration(seconds: 1));
              if (!valid()) return false;
              if ((await check('poll', ticket)).ready) {
                await prepare();
                if (!valid() || !(await check('consume', ticket)).ready) {
                  return false;
                }
                claimed = true;
                consumed = true;
                return valid();
              }
            }
            return false;
          } finally {
            if (!consumed) {
              try {
                await check('cancel', ticket);
              } catch (_) {}
            }
          }
        }

        Future<void> approve() async {
          if (!valid() || !local) throw StateError('source');

          try {
            await check('approve', pairingCode);
          } finally {
            await Future<void>.delayed(const Duration(seconds: 7));
          }
        }

        final checked = await restorePersonal(
          owner,
          items,
          approved: apply && !send ? report : null,
          localAuthority: local,
          approveTarget: send ? approve : null,
          acquire: acquire,
          verify: () async =>
              await authorized() &&
              (!claimed && remote && !send || (await check('local')).ready) &&
              valid(),
        );
        if (send) {
          if (valid()) reset('已核对原件，请在目标设备查看恢复结果');
          return;
        }
        if (!valid()) return;
        videos = [
          for (final (i, row) in items.indexed)
            if (row['video'] != null &&
                !checked.missing.any((line) => line.startsWith('第${i + 1}篇 ·')))
              '第${i + 1}篇 · ${videoCode(owner, row)}',
        ];
        report = checked;
      } else {
        final board = await repo.authenticated((a, t) => a.lifeBoard(t));
        final scope = board.scopes.singleWhere(
          (s) => s.family == info.scope && s.account == owner && s.enabled,
        );
        final latest = grantKey(scope);
        if (!valid() || apply && latest != grant) throw StateError('grant');
        grant = latest;
        refs = [
          for (final (i, r) in items.indexed)
            if (board.items.any(
              (e) =>
                  !e.incoming &&
                  e.family == info.scope &&
                  e.record == r['id'] &&
                  e.version == r['version'] &&
                  e.content == r['body'],
            ))
              '第${i + 1}篇 · 本人分享 v${r["version"]}',
        ];
        if (refs.length != items.length) throw StateError('stale');
        report = (originals: [], missing: [], stale: []);
      }
      if (apply) {
        reset(personal ? '恢复完成 · 已跳过重复和不可恢复项' : '已核对家庭引用 · 在家庭共享中查看，不复制权限');
        return;
      }
      setState(() => busy = false);
    } catch (_) {
      if (mounted && epoch == turn) reset('未写入 · 请核对密钥、缺件、过期项、设备授权和网络后重试');
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = report;
    return Column(
      children: [
        if (!opened)
          OutlinedButton(
            onPressed: () => setState(() {
              opened = true;
              result = '';
            }),
            child: Text('校验恢复清单 · ${widget.info.scope}'),
          )
        else ...[
          if (r == null) ...[
            if (personal)
              TextField(
                key: const ValueKey('restore-secret'),
                controller: keyField,
                obscureText: true,
                enableSuggestions: false,
                autocorrect: false,
                enabled: !busy,
                decoration: const InputDecoration(labelText: '个人恢复密钥'),
              ),
            TextButton(
              onPressed: busy ? null : () => run(false),
              child: const Text('生成恢复清单'),
            ),
          ] else ...[
            if (videos.isNotEmpty) ...[
              Text(
                widget.info.verifiedAt > 0
                    ? '此包曾通过异机核验，请比对原机核对码。仍须核实当前版本和删除状态。'
                    : '仅验证模拟副本，不能证明已异机备份。',
              ),
              for (final line in videos) SelectableText(line),
            ],
            for (final (title, rows) in [
              ('本人原件', r.originals),
              ('获准引用', refs),
              ('缺件', r.missing),
              ('过期或待核对', r.stale),
            ])
              Text(['$title ${rows.length}', ...rows].join('\n')),
            if (personal &&
                remote &&
                r.stale.isNotEmpty &&
                r.missing.isEmpty &&
                r.originals.isEmpty &&
                r.stale.every((s) => s.contains('需原设备'))) ...[
              const Text('原设备逐篇核对通过后，自动恢复以上原件，后续恢复依据由本机保管。'),
              TextButton(
                onPressed: busy ? null : () => run(true),
                child: const Text('确认恢复并请求原设备核对'),
              ),
            ],
            if (personal &&
                !remote &&
                r.originals.isNotEmpty &&
                r.originals.every((s) => s.contains('跳过')) &&
                r.stale.isEmpty &&
                r.missing.isEmpty) ...[
              TextField(
                key: const ValueKey('transfer-code'),
                controller: transfer,
                enabled: !busy,
                autocorrect: false,
                enableSuggestions: false,
                decoration: const InputDecoration(labelText: '本人目标设备上的核对码'),
              ),
              TextButton(
                onPressed: busy ? null : () => run(true, send: true),
                child: const Text('授权该设备恢复并接管恢复依据'),
              ),
            ],
            if (refs.isNotEmpty || r.originals.any((s) => s.contains('可恢复')))
              TextButton(
                onPressed: busy ? null : () => run(true),
                child: Text(personal ? '确认恢复原件' : '复核家庭引用'),
              ),
          ],
          TextButton(onPressed: () => reset(), child: const Text('取消恢复')),
        ],
        if (result.isNotEmpty) Text(result),
      ],
    );
  }
}

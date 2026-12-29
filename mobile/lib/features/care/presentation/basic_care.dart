import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../../../api/transport.dart';
import '../../../app/design.dart';
import '../../family/presentation/elder_invitation_card.dart';
import '../../identity/data/identity_repository.dart';

Future<void> openCarePermissions(
  BuildContext context, {
  required String familyId,
  required String ref,
  required String name,
}) => Navigator.push<void>(
  context,
  MaterialPageRoute(
    builder: (_) => CarePermissionsPage(
      scope: BasicCareScope(familyId: familyId, ref: ref, elder: false),
      name: name,
    ),
  ),
);

class CarePermissionsPage extends ConsumerStatefulWidget {
  const CarePermissionsPage({
    super.key,
    required this.scope,
    required this.name,
  });
  final BasicCareScope scope;
  final String name;
  @override
  ConsumerState<CarePermissionsPage> createState() => _CarePermissionsState();
}

class _CarePermissionsState extends ConsumerState<CarePermissionsPage>
    with WidgetsBindingObserver {
  final session = IdentityRepository.sessionRevision.value;
  BasicCareBoard? board;
  String? message;
  bool writing = false;
  bool foreground = true;
  int serial = 0;
  Timer? timer;
  Route<dynamic>? modal;
  bool get current =>
      mounted && session == IdentityRepository.sessionRevision.value;
  BasicCareScope get scope => widget.scope;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(_changed);
    load();
  }

  void _dismiss() {
    final r = modal;
    if (r != null && r.isActive) r.navigator?.removeRoute(r);
    modal = null;
  }

  void _changed() {
    timer?.cancel();
    serial++;
    _dismiss();
    if (mounted) {
      setState(() {
        board = null;
        message = '账号已变化，请返回后重新打开。';
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    if (foreground) {
      load();
      return;
    }
    timer?.cancel();
    serial++;
    if (mounted) {
      setState(() {
        board = null;
        writing = false;
      });
    }
    _dismiss();
  }

  @override
  void dispose() {
    timer?.cancel();
    IdentityRepository.sessionRevision.removeListener(_changed);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> load([
    Future<BasicCareBoard> Function(ApiClient, String)? change,
  ]) async {
    if (!current || !foreground || writing) return;
    timer?.cancel();
    final stamp = ++serial;
    if (change != null) setState(() => writing = true);
    try {
      final data = await ref
          .read(identityProvider)
          .authenticated<BasicCareBoard>((api, token) {
            if (!current || stamp != serial) {
              throw const ApiFailure('sign_in_required');
            }
            return change == null
                ? api.basicCare(scope, token)
                : change(api, token);
          });
      if (!current || stamp != serial) return;
      if (!data.enabled ||
          (board != null && data.revision != board!.revision)) {
        _dismiss();
      }
      setState(() {
        board = data;
        message = null;
      });
    } catch (e) {
      if (!current || stamp != serial) return;
      _dismiss();
      setState(() {
        board = null;
        message = switch (e is ApiFailure ? e.code : '') {
          'care_disabled' => '家长已关闭日常照护。',
          'care_changed' || 'not_author' => '权限或记录已变化，请刷新后核对。',
          'care_unavailable' => '当前账号无法照护这个孩子，请返回核对亲子或长辈关系。',
          'sign_in_required' => '请重新登录后查看。',
          _ => '未能核对照护数据。请联网刷新，核对结果后再操作。',
        };
      });
    } finally {
      if (current && stamp == serial) {
        if (writing) setState(() => writing = false);
        if (foreground && board != null) {
          timer = Timer(const Duration(seconds: 5), load);
        }
      }
    }
  }

  Future<T?> _show<T>(Widget child) async {
    final result = await showDialog<T>(
      context: context,
      builder: (c) {
        modal = ModalRoute.of(c);
        return child;
      },
    );
    modal = null;
    return result;
  }

  Future<bool> _confirm(String title, String body, String ok) async =>
      await _show<bool>(
        AlertDialog(
          title: Text(title),
          content: Text(body),
          scrollable: true,
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(ok),
            ),
          ],
        ),
      ) ==
      true;
  Future<void> _toggle(BasicCareLink l) async {
    final action = l.enabled ? '关闭' : '恢复';
    final name = board!.child;
    final who = '${l.name}（${elderRoles[l.role] ?? '长辈'}）';
    if (!await _confirm(
      '$action日常照护？',
      l.enabled
          ? '$who 将不能再查看或记录$name的睡眠、饮食和排便。已有记录和亲属关系保留，不影响其他孩子。'
          : '$who 将能查看$name的日常照护记录，并可添加、修改和删除自己填写的记录。',
      '确认$action',
    )) {
      return;
    }
    if (!current || board == null) return;
    await load(
      (api, t) => api.switchBasicCare(
        BasicCareSwitch(
          familyId: scope.familyId,
          ref: scope.ref,
          elder: false,
          relationId: l.relationId,
          enabled: !l.enabled,
          revision: l.revision,
        ),
        t,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final b = board;
    return Scaffold(
      appBar: AppBar(
        title: const Text('长辈照护权限'),
        actions: [
          IconButton(
            tooltip: '刷新长辈照护权限',
            onPressed: writing || !current ? null : () => load(),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 44),
          children: [
            Text(
              b?.child ?? widget.name,
              style: Leaf.title.copyWith(fontSize: 24),
            ),
            const SizedBox(height: 12),
            if (writing || (b == null && message == null))
              const LinearProgressIndicator(),
            if (message != null) ...[
              Text(message!),
              if (current)
                TextButton(onPressed: () => load(), child: const Text('重新核对')),
            ],
            if (b != null) ...[
              const Section('长辈照护'),
              Surface(
                padding: 16,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      b.links.isEmpty
                          ? '长辈确认加入后，默认可以查看和记录这个孩子的睡眠、饮食和排便。'
                          : '按长辈分别设置，只影响这个孩子。关闭后保留原记录和亲属关系。',
                      style: Leaf.caption,
                    ),
                    for (final l in b.links)
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          '${l.name} · ${elderRoles[l.role] ?? "长辈"}',
                        ),
                        subtitle: Text(
                          '邀请尾号 ${l.tail} · ${l.enabled ? "已开启" : "已关闭"}',
                        ),
                        value: l.enabled,
                        onChanged: writing ? null : (_) => _toggle(l),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              const Text('点底部「＋」选择「照护」来添加，记录会出现在「时光」。', style: Leaf.caption),
            ],
          ],
        ),
      ),
    );
  }
}

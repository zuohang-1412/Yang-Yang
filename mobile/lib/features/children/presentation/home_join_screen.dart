import 'package:yangyang/app/design.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../../identity/data/identity_repository.dart';
import 'review_screen_state.dart';

class HomeJoinScreen extends ConsumerStatefulWidget {
  const HomeJoinScreen({super.key});
  @override
  ConsumerState<HomeJoinScreen> createState() => _JoinState();
}

typedef _Data = (JoinList, List<FamilyOverview>);

class _JoinState extends ReviewScreenState<HomeJoinScreen, _Data> {
  @override
  String get readError => '无法核对邀请，请联网刷新。';
  @override
  String get submitError => '邀请、名单或权限可能已变化，请刷新核对。未自动重试。';
  @override
  Future<_Data> readLatest() => ref
      .read(identityProvider)
      .authenticated(
        (api, t) async =>
            (await api.homeJoins(t), (await api.myFamilies(t)).items),
      );
  static const labels = {
    'invited': '待受邀人核对',
    'review': '等待全部监护人确认',
    'joined': '已加入家庭',
    'stopped': '已停止，原有授权不变',
    'stale': '资格、档案或名单有变化，或邀请已过期。请核对原账号并重新邀请。',
  };
  Future<void> check(
    String action,
    String subject,
    Future<JoinResult> Function(ApiClient, String) send,
  ) async {
    bool family = false, relation = false, content = false;
    final positive = !['不同意', '停止邀请'].contains(action);
    final ok = await confirm(
      (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          scrollable: true,
          title: Text(action),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(subject),
              if (positive) ...[
                CheckboxListTile(
                  title: const Text('核对家庭和本人身份'),
                  value: family,
                  onChanged: (v) => update(() => family = v!),
                ),
                CheckboxListTile(
                  title: const Text('暂不建立亲属关系'),
                  value: relation,
                  onChanged: (v) => update(() => relation = v!),
                ),
                CheckboxListTile(
                  title: const Text('不共享内容或代管权'),
                  value: content,
                  onChanged: (v) => update(() => content = v!),
                ),
              ] else
                const Text('本次加入将停止，原家庭和授权不变。'),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: !positive || family && relation && content
                  ? () => Navigator.pop(context, true)
                  : null,
              child: const Text('确认'),
            ),
          ],
        ),
      ),
    );
    if (ok) {
      await refresh(
        submit: () async =>
            labels[(await ref.read(identityProvider).authenticated(send))
                .status],
      );
    }
  }

  Widget decision(
    JoinItem j,
    String label,
    String action, [
    JoinChoice? choice,
  ]) => OutlinedButton(
    onPressed: () => check(
      label,
      [j.title, ?choice?.name].join('\n'),
      (api, t) => api.decideHome(
        JoinAction(
          ref: j.ref,
          action: action,
          authorization: choice?.authorization ?? '',
        ),
        t,
      ),
    ),
    child: Text(label),
  );
  Future<bool> checkRoster(FamilyOverview h) async {
    var selected = -1;
    final checked = await confirm(
      (context) => SimpleDialog(
        title: Text('核对${h.name}的孩子'),
        children: [
          for (final (i, child) in h.children.indexed)
            SimpleDialogOption(
              onPressed: () {
                selected = i;
                Navigator.pop(context, true);
              },
              child: Text('档案 ${i + 1} · ${child.nickname}'),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('已核对，家中还没有这个孩子'),
          ),
        ],
      ),
    );
    if (!checked) return false;
    if (selected == -1) return true;
    final child = h.children[selected];
    await confirm(
      (context) => AlertDialog(
        title: Text('档案 ${selected + 1} · ${child.nickname}'),
        content: Text(
          child.parentRole == 'account_member'
              ? '孩子已有账号，无需再次加入。'
              : '请从这份原档案办理本人账号绑定。绑定功能尚未开放，本次未发送邀请，人数和代管权不变。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('返回'),
          ),
        ],
      ),
    );
    return false;
  }

  Widget invite(FamilyOverview h) {
    String id = '';
    return Card(
      key: ObjectKey(h),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          spacing: 10,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '邀请加入${h.name} · ${h.members.map((m) => m.profile.nickname).join("、")}',
            ),
            TextField(
              maxLength: 12,
              decoration: const InputDecoration(labelText: '本人或代管人的完整秧秧 ID'),
              onChanged: (v) => id = v.trim().toUpperCase(),
            ),
            for (final managed in [false, true])
              OutlinedButton(
                onPressed: () async {
                  final target = id;
                  if (!RegExp(r'^YY[0-9]{10}$').hasMatch(target)) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('请输入 YY 和十位数字')),
                    );
                    return;
                  }
                  if (!managed && !await checkRoster(h)) return;
                  if (!mounted) return;
                  await check(
                    '发送邀请',
                    '${h.name} · ${managed ? "代管人" : "本人"} $target\n邀请七天有效。',
                    (api, t) => api.inviteHome(
                      JoinInvite(
                        familyId: h.familyId,
                        rosterVersion: h.rosterVersion,
                        publicId: target,
                        managed: managed,
                      ),
                      t,
                    ),
                  );
                },
                child: Text(managed ? '请代管人选择原档案' : '邀请孩子本人核对'),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final data = details;
    return Scaffold(
      appBar: AppBar(
        title: const Text('邀请已有账号的孩子'),
        actions: [
          IconButton(
            onPressed: busy ? null : () => refresh(),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Note(
                Icons.group_add_outlined,
                '本人确认后沿用原档案和管理状态，只加入指定家庭。亲属关系和内容另行授权。无账号孩子需要全部有效监护人同意。',
                title: '沿用原档案加入小家',
                tone: Leaf.green,
                tint: Leaf.mint,
              ),
              if (busy) const LinearProgressIndicator(),
              if (message != null) Text(message!),
              if (data != null) ...[
                for (final j in data.$1.items)
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(j.title),
                          Text('${labels[j.status]} ${j.progress}'),
                          if (j.role == 'recipient' &&
                              j.status == 'invited') ...[
                            if (!j.managed)
                              decision(j, '本人确认加入', 'accept')
                            else if (data.$1.choices.isEmpty)
                              const Text('没有可用的无账号代管档案')
                            else
                              for (final c in data.$1.choices)
                                decision(j, '发起申请 · ${c.name}', 'select', c),
                          ],
                          if (j.canVote) ...[
                            decision(j, '以监护人身份同意', 'approve'),
                            decision(j, '不同意', 'oppose'),
                          ],
                          if (j.role != 'guardian' &&
                              ['review', 'invited'].contains(j.status))
                            decision(j, '停止邀请', 'cancel'),
                        ],
                      ),
                    ),
                  ),
                for (final h in data.$2) invite(h),
                if (data.$1.items.isEmpty && data.$2.isEmpty)
                  const Text('暂无邀请'),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

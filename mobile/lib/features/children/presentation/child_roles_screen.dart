import 'package:yangyang/app/design.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../../../api/transport.dart';
import '../data/child_roles_repository.dart';
import 'binding_screen.dart';

class ChildRolesScreen extends ConsumerStatefulWidget {
  const ChildRolesScreen({super.key});

  @override
  ConsumerState<ChildRolesScreen> createState() => _ChildRolesState();
}

class _ChildRolesState extends ConsumerState<ChildRolesScreen>
    with WidgetsBindingObserver {
  bool _foreground = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final active = state == AppLifecycleState.resumed;
    if (active == _foreground) return;
    if (active) ref.invalidate(childRolesProvider);
    setState(() => _foreground = active);
  }

  @override
  Widget build(BuildContext context) {
    if (!_foreground) return const SizedBox.shrink();
    final roles = ref.watch(childRolesProvider);
    void refresh() => ref.invalidate(childRolesProvider);
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        scrolledUnderElevation: 0,
        systemOverlayStyle: SystemUiOverlayStyle.dark,
        title: const Text('孩子的档案'),
        actions: [
          IconButton(
            tooltip: '刷新孩子档案',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: roles.isLoading ? null : refresh,
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 40),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 490),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Note(
                    Icons.shield_outlined,
                    '每个孩子单独核验。代管人可以维护获准的资料。重大变更需要由有效监护人分别确认。',
                    title: '监护与代管',
                  ),
                  Surface(
                    padding: 4,
                    child: Column(
                      children: [
                        ListTile(
                          leading: Mark(
                            Icons.auto_stories_outlined,
                            tone: Leaf.ochre,
                            tint: Leaf.cream,
                          ),
                          title: const Text('本家成长代记'),
                          trailing: const Icon(Icons.chevron_right_rounded),
                          onTap: () async {
                            await context.push("/growth");
                            if (context.mounted) refresh();
                          },
                        ),
                        ListTile(
                          leading: Mark(
                            Icons.link_rounded,
                            tone: Leaf.lake,
                            tint: Leaf.sky,
                          ),
                          title: const Text('为原档案绑定本人账号'),
                          trailing: const Icon(Icons.chevron_right_rounded),
                          onTap: () async {
                            await Navigator.of(context).push<void>(
                              MaterialPageRoute(
                                builder: (_) => const BindingScreen(),
                              ),
                            );
                            if (context.mounted) refresh();
                          },
                        ),
                      ],
                    ),
                  ),
                  const Section('邀请与授权'),
                  Surface(
                    padding: 4,
                    child: Column(
                      children: [
                        ListTile(
                          leading: Mark(
                            Icons.home_outlined,
                            tone: Leaf.green,
                            tint: Leaf.mint,
                          ),
                          title: const Text('在另一个家沿用档案'),
                          trailing: const Icon(Icons.chevron_right_rounded),
                          onTap: () async {
                            await context.push('/home-joins');
                            if (context.mounted) refresh();
                          },
                        ),
                        ListTile(
                          leading: Mark(
                            Icons.how_to_reg_outlined,
                            tone: Leaf.clay,
                            tint: Leaf.blush,
                          ),
                          title: const Text('重大变更'),
                          trailing: const Icon(Icons.chevron_right_rounded),
                          onTap: () async {
                            await context.push('/guardian-reviews');
                            if (context.mounted) refresh();
                          },
                        ),
                        ListTile(
                          leading: Mark(
                            Icons.policy_outlined,
                            tone: Leaf.green,
                            tint: Leaf.mint,
                          ),
                          title: const Text('授权与复核'),
                          trailing: const Icon(Icons.chevron_right_rounded),
                          onTap: () async {
                            await context.push('/child-reviews');
                            if (context.mounted) refresh();
                          },
                        ),
                      ],
                    ),
                  ),
                  const Section('档案列表'),
                  roles.when(
                    skipLoadingOnRefresh: false,
                    loading: () => const LinearProgressIndicator(),
                    error: (error, _) {
                      final expired =
                          error is ApiFailure &&
                          error.code == 'sign_in_required';
                      return Column(
                        children: [
                          Text(expired ? '登录已过期，请重新登录。' : '暂时无法核对资格，请稍后重试。'),
                          const SizedBox(height: 10),
                          OutlinedButton(
                            onPressed: expired
                                ? () => context.go('/')
                                : refresh,
                            child: Text(expired ? '返回首页' : '重试'),
                          ),
                        ],
                      );
                    },
                    data: (items) => items.isEmpty
                        ? const Padding(
                            padding: EdgeInsets.symmetric(vertical: 32),
                            child: Text(
                              '暂无可查看的孩子档案',
                              textAlign: TextAlign.center,
                              style: _note,
                            ),
                          )
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              for (final item in items) _ChildCard(item),
                            ],
                          ),
                  ),
                  const Text(
                    '本地模拟核验，仅用于开发测试。',
                    textAlign: TextAlign.center,
                    style: _note,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

const _note = TextStyle(fontSize: 15, height: 1.55, color: Color(0xFF526754));

class _ChildCard extends StatelessWidget {
  const _ChildCard(this.item);

  final ChildRoles item;

  String _person(String nickname, bool me) => me ? '$nickname（我）' : nickname;

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(bottom: 16),
    padding: const EdgeInsets.all(18),
    decoration: BoxDecoration(
      color: Colors.white,
      border: Border.all(color: Leaf.line),
      borderRadius: BorderRadius.circular(22),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            CircleAvatar(
              backgroundColor: const Color(0xFFFFFBF1),
              child: Image.asset(
                'assets/sprout.png',
                width: 26,
                excludeFromSemantics: true,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                item.childName,
                style: const TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
        const Divider(height: 24),
        _People('有效监护人', [
          for (final g in item.guardians) _person(g.nickname, g.isMe),
        ]),
        const SizedBox(height: 12),
        _People('日常代管人', [
          for (final m in item.managers)
            '${_person(m.nickname, m.isMe)} · ${m.role == 'primary' ? '主要代管' : '共同代管'}',
        ]),
        const SizedBox(height: 14),
        Row(
          children: [
            Icon(
              item.canConfirmAsGuardian
                  ? Icons.verified_outlined
                  : Icons.info_outline,
              size: 18,
            ),
            const SizedBox(width: 7),
            Expanded(
              child: Text(
                item.canConfirmAsGuardian ? '你可以参与重大变更的确认' : '你没有这份档案的监护确认资格',
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  height: 1.5,
                ),
              ),
            ),
          ],
        ),
      ],
    ),
  );
}

class _People extends StatelessWidget {
  const _People(this.label, this.names);
  final String label;
  final List<String> names;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Flexible(
        flex: 2,
        fit: FlexFit.tight,
        child: Text(label, style: _note),
      ),
      const SizedBox(width: 8),
      Expanded(
        flex: 3,
        child: Text(
          names.isEmpty ? '暂无' : names.join('\n'),
          style: const TextStyle(fontWeight: FontWeight.w600, height: 1.5),
        ),
      ),
    ],
  );
}

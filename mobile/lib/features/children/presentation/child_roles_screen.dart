import 'package:yangyang/app/design.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../../../api/transport.dart';
import '../data/child_roles_repository.dart';
import 'binding_screen.dart';
import '../../birth_story.dart';
import '../../identity/data/identity_repository.dart';
import '../../family/presentation/invitation_widgets.dart';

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

  Future<void> _story() async {
    final repo = ref.read(identityProvider);
    final revision = IdentityRepository.sessionRevision.value;
    try {
      final owner = await repo.diaryOwner();
      if (!mounted ||
          !_foreground ||
          revision != IdentityRepository.sessionRevision.value) {
        return;
      }
      if (owner == null) {
        context.go('/');
        return;
      }
      await Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => BirthStory(repo, owner)));
    } on PlatformException {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('请解锁设备后重试。')));
      }
    } on ApiFailure {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('暂时无法打开，请稍后再试。')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_foreground) return const SizedBox.shrink();
    final roles = ref.watch(childRolesProvider);
    void refresh() => ref.invalidate(childRolesProvider);
    Future<void> visit(String path) async {
      await context.push(path);
      if (mounted) refresh();
    }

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
                        ? const Surface(
                            padding: 22,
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
                  const Section('成长记录'),
                  Surface(
                    padding: 0,
                    child: Column(
                      children: [
                        FamilyLink(
                          Icons.auto_stories_outlined,
                          '本家成长代记',
                          () => visit('/growth'),
                        ),
                        const Divider(height: 1, indent: 16, endIndent: 16),
                        FamilyLink(
                          Icons.local_florist_outlined,
                          '给宝宝留出生故事',
                          _story,
                          tone: Leaf.ochre,
                          tint: Leaf.cream,
                        ),
                      ],
                    ),
                  ),
                  const Section('监护与授权'),
                  Surface(
                    padding: 0,
                    child: Column(
                      children: [
                        FamilyLink(
                          Icons.how_to_reg_outlined,
                          '重大变更',
                          () => visit('/guardian-reviews'),
                          note: '需监护人确认',
                        ),
                        const Divider(height: 1, indent: 16, endIndent: 16),
                        FamilyLink(
                          Icons.policy_outlined,
                          '授权与复核',
                          () => visit('/child-reviews'),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  Surface(
                    padding: 0,
                    child: ExpansionTile(
                      title: Text(
                        '绑定账号或沿用档案',
                        style: Leaf.title.copyWith(fontSize: 16),
                      ),
                      childrenPadding: const EdgeInsets.only(bottom: 6),
                      children: [
                        FamilyLink(Icons.link_rounded, '为原档案绑定本人账号', () async {
                          await Navigator.of(context).push<void>(
                            MaterialPageRoute(
                              builder: (_) => const BindingScreen(),
                            ),
                          );
                          if (mounted) refresh();
                        }),
                        FamilyLink(
                          Icons.home_outlined,
                          '在另一个家沿用档案',
                          () => visit('/home-joins'),
                        ),
                      ],
                    ),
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
    margin: const EdgeInsets.only(bottom: 8),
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
                item.canConfirmAsGuardian ? '你可以确认重大变更' : '重大变更需由监护人确认',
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

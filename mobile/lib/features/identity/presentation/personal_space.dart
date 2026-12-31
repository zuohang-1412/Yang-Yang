part of 'account_screen.dart';

void _toast(BuildContext context, String message) {
  ScaffoldMessenger.of(context)
    ..clearSnackBars()
    ..showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 2)),
    );
}

Future<void> _copyId(BuildContext context, String id) async {
  final revision = IdentityRepository.sessionRevision.value;
  var message = '已复制秧秧 ID';
  try {
    await Clipboard.setData(ClipboardData(text: id));
  } on Exception {
    message = '复制失败，请长按秧秧 ID 手动复制。';
  }
  if (context.mounted && revision == IdentityRepository.sessionRevision.value) {
    _toast(context, message);
  }
}

class _PersonalSpace extends StatelessWidget {
  const _PersonalSpace({
    required this.profile,
    required this.repo,
    required this.busy,
    required this.onSaved,
    required this.onClosed,
    required this.signOut,
  });
  final Profile profile;
  final IdentityRepository repo;
  final bool busy;
  final ValueChanged<Profile> onSaved;
  final VoidCallback onClosed, signOut;

  Future<void> _logout(BuildContext context) async {
    final revision = IdentityRepository.sessionRevision.value;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('退出此设备？'),
        content: const Text('本次登录和设备同步资格将失效。其他设备、家庭关系和账号仍保留。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Leaf.clay),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('确认退出'),
          ),
        ],
      ),
    );
    if (confirmed == true &&
        context.mounted &&
        revision == IdentityRepository.sessionRevision.value) {
      signOut();
    }
  }

  @override
  Widget build(BuildContext context) {
    final owner = profile.yangyangId;
    final narrow =
        MediaQuery.sizeOf(context).width < 355 ||
        MediaQuery.textScalerOf(context).scale(14) > 17;
    void open(Widget page) {
      final revision = IdentityRepository.sessionRevision.value;
      Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => ValueListenableBuilder(
            valueListenable: IdentityRepository.sessionRevision,
            builder: (_, current, _) => current == revision
                ? page
                : Scaffold(
                    appBar: AppBar(),
                    body: const Center(child: Text('账号已切换，请返回后重新打开。')),
                  ),
          ),
        ),
      );
    }

    void edit() => open(_ProfileEditor(profile: profile, onSaved: onSaved));
    final editButton = TextButton(
      onPressed: edit,
      style: TextButton.styleFrom(
        backgroundColor: const Color(0xFFE8EFE6),
        shape: const StadiumBorder(),
        minimumSize: const Size(72, 32),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
      ),
      child: const Text('编辑资料'),
    );
    final id = Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text('秧秧 ID  ', style: Leaf.caption.copyWith(fontSize: 13)),
        SelectableText(
          owner,
          style: Leaf.caption.copyWith(
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
        ),
        IconButton(
          tooltip: '复制秧秧 ID',
          onPressed: () => _copyId(context, owner),
          icon: const Icon(Icons.copy_rounded, size: 16, color: Leaf.green),
        ),
      ],
    );
    return AbsorbPointer(
      absorbing: busy,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              ProfileAvatar(
                owner: owner,
                preset: profile.avatar,
                photo: profile.avatarPhoto,
                size: 74,
              ),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            profile.nickname,
                            style: Leaf.title.copyWith(fontSize: 23),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (!narrow) editButton,
                      ],
                    ),
                    if (narrow) editButton else id,
                  ],
                ),
              ),
            ],
          ),
          if (narrow) id,
          if (serverRecordsEnabled)
            _Group(
              children: [
                _Setting(
                  Icons.spa_outlined,
                  '社区身份',
                  onTap: () => open(CommunityPage(owner, repo)),
                ),
                _Setting(
                  Icons.policy_outlined,
                  '公开经验治理',
                  onTap: () => open(ModerationPage(owner, repo)),
                ),
                _Setting(
                  Icons.groups_outlined,
                  "兴趣小组",
                  onTap: () => open(GroupsPage(owner, repo)),
                ),
                _Setting(
                  Icons.favorite_border,
                  '互动与个性化推荐',
                  onTap: () => open(ExperiencePage(owner, repo, feed: true)),
                ),
                _Setting(
                  Icons.manage_search,
                  "按话题查经验",
                  onTap: () => open(ExperiencePage(owner, repo, topics: true)),
                ),
                _Setting(
                  Icons.bookmarks_outlined,
                  "经验收藏与讨论",
                  onTap: () => open(ExperiencePage(owner, repo)),
                ),
                _Setting(
                  Icons.visibility_outlined,
                  '分享前检查',
                  onTap: () => open(SharingPage(owner, repo)),
                ),
                _Setting(
                  Icons.rate_review_outlined,
                  '好物追评',
                  onTap: () => open(FollowUpPage(owner, repo)),
                ),
              ],
            ),
          if (serverRecordsEnabled) ...[
            const _Label('日常'),
            _Group(
              children: [
                _Setting(
                  Icons.directions_walk_rounded,
                  '运动计划',
                  onTap: () => open(PlanEntry(owner, repo).page),
                ),
                _Setting(
                  Icons.spa_outlined,
                  '个人工具',
                  tone: Leaf.clay,
                  tint: Leaf.blush,
                  onTap: () => open(PersonalTools(owner, repo).page),
                ),
              ],
            ),
          ],
          const _Label('我的设置'),
          _Group(
            children: [
              if (serverRecordsEnabled)
                _Setting(
                  Icons.tune_rounded,
                  '首页设置',
                  detail: narrow ? null : '常用入口',
                  onTap: () => open(ChildHomePage(repo, owner)),
                ),
              const AppLockTile(compact: true),
              if (serverRecordsEnabled)
                _Setting(
                  Icons.people_outline_rounded,
                  '接收家人分享',
                  onTap: () => editShareReception(context, repo, owner),
                ),
              _Setting(
                Icons.phone_iphone_rounded,
                '我的设备',
                tone: Leaf.lake,
                tint: Leaf.sky,
                onTap: () => open(const Devices()),
              ),
              _Setting(
                Icons.verified_user_outlined,
                '账号与安全',
                tone: Leaf.ochre,
                tint: Leaf.cream,
                detail: narrow ? null : '密码与换绑',
                onTap: () async {
                  final closed = await Navigator.push<bool>(
                    context,
                    MaterialPageRoute(
                      builder: (_) =>
                          _AccountSecurity(profile: profile, onSaved: onSaved),
                    ),
                  );
                  if (closed == true && context.mounted) onClosed();
                },
              ),
            ],
          ),
          const _Label('档案管理'),
          _Group(
            children: [
              if (serverRecordsEnabled)
                _Setting(
                  Icons.person_outline,
                  '我的档案',
                  detail: narrow ? null : '家长协助范围',
                  onTap: () => open(myProfile(repo, owner)),
                ),
              if (serverRecordsEnabled)
                _Setting(
                  Icons.inventory_2_outlined,
                  "带走自己的故事",
                  onTap: () => open(StoryExport(repo, owner)),
                ),
              if (serverRecordsEnabled)
                _Setting(
                  Icons.history_edu,
                  "时光传承",
                  onTap: () => open(LegacyPage(repo, owner)),
                ),
              if (serverRecordsEnabled)
                _Setting(
                  Icons.card_giftcard,
                  "家人选礼",
                  onTap: () => open(FamilyGift(repo, owner)),
                ),
              _Setting(
                Icons.timeline,
                '人生档案库',
                onTap: () => open(LifeTimeline(owner, repo)),
              ),
              _Setting(
                Icons.swap_horiz_rounded,
                '移交主要代管权',
                tone: Leaf.clay,
                tint: Leaf.blush,
                onTap: () => open(const PrimaryScreen()),
              ),
              _Setting(
                Icons.badge_outlined,
                '独立管理档案',
                onTap: () => open(const IndependentScreen()),
              ),
            ],
          ),
          const SizedBox(height: 20),
          TextButton(
            onPressed: busy ? null : () => _logout(context),
            style: TextButton.styleFrom(foregroundColor: Leaf.soft),
            child: const Text('退出此设备'),
          ),
        ],
      ),
    );
  }
}

class _Label extends StatelessWidget {
  const _Label(this.title);
  final String title;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 20, 4, 8),
    child: Semantics(
      header: true,
      child: Text(
        title,
        style: Leaf.caption.copyWith(fontWeight: FontWeight.w600, fontSize: 13),
      ),
    ),
  );
}

class _Group extends StatelessWidget {
  const _Group({required this.children});
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => Surface(
    padding: 0,
    child: Column(
      children: [
        for (final (index, item) in children.indexed) ...[
          if (index > 0) const Divider(height: 1, indent: 62, endIndent: 15),
          item,
        ],
      ],
    ),
  );
}

class _Setting extends StatelessWidget {
  const _Setting(
    this.icon,
    this.title, {
    this.tone = Leaf.green,
    this.tint = Leaf.mint,
    this.detail,
    required this.onTap,
  });
  final IconData icon;
  final Color tone, tint;
  final String title;
  final String? detail;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 13),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: tint,
              borderRadius: BorderRadius.circular(11),
            ),
            child: Icon(icon, size: 19, color: tone),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              title,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
          ),
          if (detail != null)
            Text(detail!, style: Leaf.caption.copyWith(fontSize: 12)),
          const Icon(
            Icons.chevron_right_rounded,
            color: Color(0xFF96A799),
            size: 18,
          ),
        ],
      ),
    ),
  );
}

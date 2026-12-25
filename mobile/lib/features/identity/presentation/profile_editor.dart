part of 'account_screen.dart';

class _ProfileEditor extends ConsumerStatefulWidget {
  const _ProfileEditor({required this.profile, required this.onSaved});
  final Profile profile;
  final ValueChanged<Profile> onSaved;
  @override
  ConsumerState<_ProfileEditor> createState() => _ProfileEditorState();
}

class _ProfileEditorState extends ConsumerState<_ProfileEditor> {
  late Profile profile = widget.profile;
  late final name = TextEditingController(text: profile.nickname);
  final bio = TextEditingController(),
      city = TextEditingController(),
      interests = TextEditingController();
  final revision = IdentityRepository.sessionRevision.value;
  String get owner => profile.yangyangId;
  AvatarChoice? portrait;
  bool changedAvatar = false;
  bool loading = true, busy = false;
  String? error;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final data = await ref.read(identityProvider).localProfile(owner);
      if (!mounted || revision != IdentityRepository.sessionRevision.value) {
        return;
      }
      bio.text = data.bio;
      city.text = data.city;
      interests.text = data.interests;
      portrait =
          accountPortrait(profile.avatar, profile.avatarPhoto) ??
          (avatar: data.avatar, photo: data.photo);
    } catch (_) {
      error = '暂时无法读取本机资料，请解锁后重试。';
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  void dispose() {
    for (final c in [name, bio, city, interests]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> choose() async {
    FocusScope.of(context).unfocus();
    final choice = await showModalBottomSheet<AvatarChoice>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => AvatarPicker(
        selected: portrait!.photo == null ? portrait!.avatar : null,
      ),
    );
    if (mounted && choice != null) {
      setState(() {
        portrait = choice;
        changedAvatar = true;
      });
    }
  }

  Future<void> save() async {
    if (busy || revision != IdentityRepository.sessionRevision.value) return;
    FocusScope.of(context).unfocus();
    final nickname = name.text.trim();
    if (nickname.isEmpty || nickname.runes.length > 24) {
      setState(() => error = '请输入 1 至 24 个字的昵称。');
      return;
    }
    final repo = ref.read(identityProvider);
    final data = LocalProfile(
      avatar: portrait!.avatar,
      photo: portrait!.photo,
      bio: bio.text.trim(),
      city: city.text.trim(),
      interests: interests.text.trim(),
    );
    setState(() {
      busy = true;
      error = null;
    });
    var renamed = false;
    try {
      if (nickname != profile.nickname) {
        final result = await repo.updateProfile(
          owner,
          (api, token) => api.renameSelf(Nickname(nickname: nickname), token),
        );
        if (!mounted || revision != IdentityRepository.sessionRevision.value) {
          return;
        }
        profile = result;
        widget.onSaved(result);
        renamed = true;
      }
      if (changedAvatar) {
        final result = await repo.updateProfile(
          owner,
          (api, token) => api.setFamilyAvatar(
            FamilyAvatar(
              avatar: data.avatar,
              photo: data.photo == null ? '' : base64Encode(data.photo!),
            ),
            token,
          ),
        );
        if (!mounted || revision != IdentityRepository.sessionRevision.value) {
          return;
        }
        profile = result;
        widget.onSaved(result);
      }
      await repo.saveLocalProfile(owner, data);
      if (!mounted || revision != IdentityRepository.sessionRevision.value) {
        return;
      }
      ref.invalidate(localProfileProvider((owner, revision)));
      Navigator.pop(context);
      _toast(context, '个人资料已保存');
    } on ApiFailure catch (e) {
      error = switch (e.code) {
        'session_changed' || 'sign_in_required' => '登录已失效，请重新登录。',
        'invalid_input' || 'nickname_required' => '请输入 1 至 24 个字的昵称。',
        _ => '未能确认资料更新，请检查网络后重试。',
      };
    } catch (_) {
      error = renamed ? '昵称已更新，本机资料保存失败，请重新保存。' : '本机资料保存失败，请解锁后重试。';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget field(
    String label,
    TextEditingController controller,
    int limit,
    String hint, {
    int lines = 1,
  }) => TextField(
    controller: controller,
    maxLength: limit,
    maxLines: lines,
    enabled: !busy,
    textInputAction: lines > 1 ? TextInputAction.newline : TextInputAction.next,
    decoration: InputDecoration(
      labelText: label,
      floatingLabelBehavior: FloatingLabelBehavior.always,
      hintText: hint,
      counterText: '',
      contentPadding: const EdgeInsets.symmetric(vertical: 12),
      border: InputBorder.none,
      enabledBorder: InputBorder.none,
      disabledBorder: InputBorder.none,
      focusedBorder: const UnderlineInputBorder(
        borderSide: BorderSide(color: Leaf.green),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !busy,
    child: Scaffold(
      appBar: AppBar(
        title: const Text('编辑资料'),
        actions: [
          TextButton(
            onPressed: busy || portrait == null ? null : save,
            child: const Text('保存'),
          ),
        ],
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 32),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 470),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (loading || busy) const LinearProgressIndicator(),
                  if (error != null)
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        error!,
                        style: const TextStyle(color: Leaf.clay),
                      ),
                    ),
                  if (!loading && portrait == null)
                    TextButton(onPressed: load, child: const Text('重新读取')),
                  if (portrait case final choice?) ...[
                    Center(
                      child: TextButton(
                        onPressed: busy ? null : choose,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            AvatarImage(
                              avatar: choice.avatar,
                              photo: choice.photo,
                              size: 94,
                            ),
                            const SizedBox(height: 8),
                            const Text('更换头像'),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    _Fields([
                      field('昵称', name, 24, '起一个昵称'),
                      field('个人简介', bio, 80, '写几句介绍自己的话…', lines: 2),
                    ]),
                    const SizedBox(height: 10),
                    const Text('昵称限 24 字。简介限 80 字，仅自己可见。', style: Leaf.caption),
                    const _Label('更多资料 · 选填，仅自己可见'),
                    _Fields([
                      field('常住城市', city, 24, '例如，杭州'),
                      field('兴趣爱好', interests, 48, '例如，摄影、园艺'),
                    ]),
                    const SizedBox(height: 10),
                    const Text('简介、城市和兴趣仅保存在本机。', style: Leaf.caption),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class _Fields extends StatelessWidget {
  const _Fields(this.children);
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => Surface(
    padding: 0,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Column(
        children: [
          for (final (index, child) in children.indexed) ...[
            if (index > 0) const Divider(height: 1),
            child,
          ],
        ],
      ),
    ),
  );
}

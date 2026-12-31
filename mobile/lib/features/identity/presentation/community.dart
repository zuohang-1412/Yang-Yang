import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../data/identity_repository.dart';

const _aliases = ['晚风', '晨星', '青岚', '溪月'];
const _suffixes = ['小屋', '漫游', '听雨', '看海'];
final _names = {
  for (final name in _aliases)
    for (final suffix in ['', ..._suffixes]) '$name$suffix',
};
const _portraits = {
  '松树': Icons.park_outlined,
  '花朵': Icons.local_florist_outlined,
  '太阳': Icons.wb_sunny_outlined,
};
const _intros = ['喜欢散步', '爱读好书', '记录四季'];

CommunityPreview? checkedCommunity(CommunityPreview value) {
  if (value.toJson().values.every((v) => v == '')) return null;
  if (!RegExp(r'^cm_[0-9a-f]{32}$').hasMatch(value.publicId) ||
      !_names.contains(value.alias) ||
      !_portraits.containsKey(value.portrait) ||
      !_intros.contains(value.intro)) {
    throw const FormatException();
  }
  return value;
}

class CommunityPage extends StatefulWidget {
  const CommunityPage(this.owner, this.repo, {super.key});
  final String owner;
  final IdentityRepository repo;
  @override
  State<CommunityPage> createState() => _CommunityPageState();
}

class _CommunityPageState extends State<CommunityPage> {
  final revision = IdentityRepository.sessionRevision.value;
  String? alias, portrait, intro;
  CommunityPreview? saved;
  bool busy = false, loaded = false, failed = false, preview = false;
  @override
  void initState() {
    super.initState();
    request();
  }

  Future<void> request() async {
    if (busy || revision != IdentityRepository.sessionRevision.value) return;
    setState(() {
      busy = true;
      failed = false;
    });
    try {
      final draft = loaded
          ? CommunityDraft(alias: alias!, portrait: portrait!, intro: intro!)
          : null;
      final result = checkedCommunity(
        await widget.repo.authenticatedOwner(
          widget.owner,
          (api, t) => draft == null
              ? api.communityPreview(t)
              : api.saveCommunity(draft, t),
        ),
      );
      if (!mounted || revision != IdentityRepository.sessionRevision.value) {
        return;
      }
      if (draft != null &&
          (result == null ||
              result.alias != alias ||
              result.portrait != portrait ||
              result.intro != intro ||
              (saved != null && result.publicId != saved!.publicId))) {
        throw const FormatException();
      }
      saved = result;
      alias = result?.alias;
      portrait = result?.portrait;
      intro = result?.intro;
      loaded = true;
      preview = draft != null;
    } catch (_) {
      failed = true;
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  Widget choices(
    String title,
    Iterable<String> options,
    String? selected,
    ValueChanged<String> change,
  ) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(title, style: Theme.of(context).textTheme.titleMedium),
      Wrap(
        spacing: 8,
        children: [
          for (final option in options)
            ChoiceChip(
              label: Text(option),
              avatar: _portraits.containsKey(option)
                  ? Icon(_portraits[option])
                  : null,
              selected: selected == option,
              onSelected: busy
                  ? null
                  : (_) => setState(() {
                      failed = false;
                      change(option);
                    }),
            ),
        ],
      ),
      const SizedBox(height: 14),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final card = saved;
    return Scaffold(
      appBar: AppBar(title: Text(preview ? '公开资料预览' : '社区身份')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            const Text('社区尚未开放，仅本人可预览。独立昵称不代表匿名。不会关联家庭资料或私人记忆，也不会授予家庭访问权限。'),
            const SizedBox(height: 20),
            if (preview && card != null) ...[
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    children: [
                      CircleAvatar(
                        radius: 32,
                        child: Icon(
                          _portraits[card.portrait],
                          semanticLabel: card.portrait,
                          size: 32,
                        ),
                      ),
                      Text(
                        card.alias,
                        style: Theme.of(context).textTheme.headlineSmall,
                      ),
                      Text(card.intro),
                      const SizedBox(height: 12),
                      Text(card.publicId),
                    ],
                  ),
                ),
              ),
              TextButton(
                onPressed: () => setState(() => preview = false),
                child: const Text('继续编辑'),
              ),
            ] else if (loaded) ...[
              if (card == null) const Text('尚未设置，请分别选择三项。'),
              choices(
                '社区昵称',
                _aliases,
                alias?.substring(0, 2),
                (v) => alias = v + (alias?.substring(2) ?? ''),
              ),
              if (alias != null)
                choices(
                  '昵称后缀',
                  ['无', ..._suffixes],
                  alias!.length == 2 ? '无' : alias!.substring(2),
                  (v) => alias = alias!.substring(0, 2) + (v == '无' ? '' : v),
                ),
              choices('社区头像', _portraits.keys, portrait, (v) => portrait = v),
              choices('一句话介绍', _intros, intro, (v) => intro = v),
              FilledButton(
                onPressed:
                    busy || alias == null || portrait == null || intro == null
                    ? null
                    : request,
                child: Text(failed ? '重试保存' : '保存并预览'),
              ),
              if (card != null && !failed)
                TextButton(
                  onPressed: busy ? null : () => setState(() => preview = true),
                  child: const Text('预览已保存资料'),
                ),
            ],
            if (busy) const LinearProgressIndicator(),
            if (failed) ...[
              const Text('未能确认资料，请检查网络和登录状态后重试。'),
              if (!loaded)
                TextButton(onPressed: request, child: const Text('重新读取')),
            ],
          ],
        ),
      ),
    );
  }
}

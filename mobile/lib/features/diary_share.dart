part of 'diary.dart';

class _ShareSheet extends StatelessWidget {
  const _ShareSheet({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.children,
    required this.action,
  });

  final String title, subtitle;
  final IconData icon;
  final List<Widget> children;
  final Widget action;

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .79,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Mark(icon),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(title, style: Leaf.title.copyWith(fontSize: 23)),
                ),
                CloseButton(onPressed: () => Navigator.pop(context)),
              ],
            ),
            const SizedBox(height: 8),
            Text(subtitle, style: Leaf.caption),
            const SizedBox(height: 14),
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: children,
                ),
              ),
            ),
            const SizedBox(height: 14),
            action,
          ],
        ),
      ),
    ),
  );
}

String _familyShareName(String label) =>
    label.replaceFirst(RegExp(r' · [0-9a-f]{8}$'), '');

String _readableShare(String text) {
  final line = text.indexOf('\n');
  if (line == -1) return text;
  final head = text.substring(0, line);
  final separator = head.indexOf(' · ');
  if (separator == -1) return text;
  final date = sharedMomentDay(text);
  if (date == null) return text;
  return '${head.substring(0, separator)} · ${minuteLabel(date.toLocal())}\n${text.substring(line + 1)}';
}

Widget _shareAvatar(Audience person) {
  final avatar = person.avatar;
  return LocalProfile.avatars.containsKey(avatar)
      ? AvatarImage(avatar: avatar!, size: 42)
      : CircleAvatar(
          backgroundColor: Leaf.mint,
          foregroundColor: Leaf.green,
          child: Text(person.name.isEmpty ? '？' : person.name.characters.first),
        );
}

class _ShareRecipients extends StatefulWidget {
  const _ShareRecipients({required this.options});
  final Map<Audience, String> options;

  @override
  State<_ShareRecipients> createState() => _ShareRecipientsState();
}

class _ShareRecipientsState extends State<_ShareRecipients> {
  final selected = <Audience>{};

  @override
  Widget build(BuildContext context) {
    final homes = widget.options.values.toSet();
    return _ShareSheet(
      title: '分享给家人',
      subtitle: '选择同一个家里的接收人，下一步预览这条记录。',
      icon: Icons.people_outline_rounded,
      action: FilledButton(
        onPressed: selected.isEmpty
            ? null
            : () => Navigator.pop(context, selected),
        child: Text(selected.isEmpty ? '预览分享' : '预览分享（${selected.length} 人）'),
      ),
      children: [
        for (final home in homes)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Surface(
              padding: 12,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    homes
                                .where(
                                  (value) =>
                                      _familyShareName(value) ==
                                      _familyShareName(home),
                                )
                                .length >
                            1
                        ? home
                        : _familyShareName(home),
                    style: Leaf.caption,
                  ),
                  for (final entry in widget.options.entries.where(
                    (entry) => entry.value == home,
                  ))
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      secondary: _shareAvatar(entry.key),
                      title: Text(entry.key.name),
                      subtitle: Text(entry.key.id, style: Leaf.caption),
                      value: selected.contains(entry.key),
                      onChanged:
                          selected.isNotEmpty &&
                              selected.first.family != entry.key.family
                          ? null
                          : (enabled) => setState(() {
                              if (enabled == true) {
                                selected.add(entry.key);
                              } else {
                                selected.remove(entry.key);
                              }
                            }),
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

class _SharePreview extends StatelessWidget {
  const _SharePreview({
    required this.home,
    required this.people,
    required this.preview,
    required this.date,
    required this.kind,
    required this.automatedRetry,
  });

  final String home, preview, kind;
  final DateTime? date;
  final List<Audience> people;
  final bool automatedRetry;

  @override
  Widget build(BuildContext context) {
    final content = _readableShare(preview);
    final header = date == null ? kind : '$kind · ${minuteLabel(date!)}';
    return _ShareSheet(
      title: '预览分享',
      subtitle: '${_familyShareName(home)} · ${people.length} 位接收人',
      icon: Icons.ios_share_rounded,
      action: FilledButton(
        onPressed: () => Navigator.pop(context, true),
        child: const Text('确认分享'),
      ),
      children: [
        Surface(
          padding: 12,
          child: Column(
            children: [
              for (final person in people)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: _shareAvatar(person),
                  title: Text(person.name),
                  subtitle: Text(person.id, style: Leaf.caption),
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Surface(
          color: Leaf.cream,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(header, style: Leaf.caption),
              if (sharedDiaryTitle(preview) case final String title)
                Text(title, style: Leaf.title),
              const SizedBox(height: 8),
              Text(
                content.startsWith('$header\n')
                    ? content.substring(header.length + 1)
                    : content,
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Text(
          automatedRetry ? '仅发送所选文字。允许前台重试本次分享。' : '这次只分享文字。',
          style: Leaf.caption,
        ),
      ],
    );
  }
}

String _sharedDiaryPeer(String label) =>
    label.split(RegExp(r' · YY[0-9]{10}(?: · |$)')).first;

class _IncomingDiaryCard extends StatelessWidget {
  const _IncomingDiaryCard(this.item, {this.onManage});

  final LifeItem item;
  final VoidCallback? onManage;

  @override
  Widget build(BuildContext context) {
    final date = sharedMomentDay(item.content);
    final kind = serverRecordsEnabled ? _sharedKind(item.content) : null;
    final body = date == null
        ? item.content
        : item.content.substring(item.content.indexOf('\n') + 1);
    final split = body.indexOf('\n');
    final hasDetail =
        split > 0 &&
        switch (kind) {
          MomentKind.money => body.startsWith('支出 ¥'),
          MomentKind.health => body.startsWith('体温 '),
          MomentKind.schedule => body.startsWith('开始 '),
          MomentKind.date => body.startsWith('地点 '),
          _ => false,
        };
    if (serverRecordsEnabled) {
      final peer = _sharedDiaryPeer(item.peer);
      final category = kind ?? MomentKind.diary;
      final lines = body.split('\n');
      final goods = lines.where(
        (line) => line.startsWith('已购 ') || line.startsWith('待购 '),
      );
      final caption = hasDetail ? body.substring(split + 1) : body;
      final title = switch (category) {
        MomentKind.diary => sharedDiaryTitle(item.content) ?? '未命名日记',
        MomentKind.shopping => lines.firstWhere(
          (line) => line.trim().isNotEmpty && !goods.contains(line),
          orElse: () => category.label,
        ),
        _ => caption.trim().isEmpty ? category.label : caption.trim(),
      };
      final value = switch (category) {
        MomentKind.health ||
        MomentKind.money when hasDetail => lines.first.substring(3),
        MomentKind.shopping when goods.isNotEmpty =>
          '${goods.where((line) => line.startsWith('已购 ')).length}/${goods.length}',
        _ => null,
      };
      return RecordLink(
        key: ValueKey((item.family, item.record)),
        identity: (item.content, item.peer, item.incoming),
        row: (open) => MomentRow(
          kind: category,
          title: title,
          meta: _timeOf(date),
          value: value,
          shared: true,
          onTap: open,
        ),
        detail: (_) => RecordPage(
          kind: category,
          title: title,
          date: date == null ? null : minuteLabel(date),
          shared: true,
          visibility: item.incoming ? '$peer分享给你' : '你分享给$peer',
          actions: onManage == null
              ? null
              : TextButton(onPressed: onManage, child: const Text('管理分享')),
          children: [
            if (category == MomentKind.diary)
              Text(body, style: const TextStyle(fontSize: 18, height: 1.8))
            else if (category == MomentKind.shopping) ...[
              if (value != null)
                Text(
                  '已购 $value 项',
                  style: Leaf.title.copyWith(color: category.tone),
                ),
              for (final line in lines)
                if (line.startsWith('已购 ') || line.startsWith('待购 '))
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(line.substring(3)),
                    trailing: Icon(
                      line.startsWith('已购 ')
                          ? Icons.check_box
                          : Icons.check_box_outline_blank,
                      semanticLabel: line.substring(0, 2),
                    ),
                  )
                else if (line.trim() != title && line.isNotEmpty)
                  Text(line),
            ] else if (hasDetail)
              Text(
                lines.first,
                style: Leaf.title.copyWith(color: category.tone),
              ),
          ],
        ),
      );
    }
    return Card(
      key: ValueKey((item.family, item.record)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Mark(Icons.favorite_outline_rounded),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.incoming
                            ? '${_sharedDiaryPeer(item.peer)}分享给你'
                            : '你分享给${_sharedDiaryPeer(item.peer)}',
                        style: Leaf.title.copyWith(fontSize: 16),
                      ),
                      if (date != null)
                        Text(minuteLabel(date), style: Leaf.caption),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(body, style: const TextStyle(fontSize: 17, height: 1.7)),
            if (onManage != null)
              TextButton(onPressed: onManage, child: const Text('管理分享')),
          ],
        ),
      ),
    );
  }
}

Future<LifeScope?> chooseLifeScope(
  BuildContext context,
  List<LifeScope> choices,
  String id,
  void Function(ModalRoute<bool>?) track,
) async {
  final scopes = choices.where((s) => s.account == id);
  LifeScope? selected;
  await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (context) {
      track(ModalRoute.of<bool>(context));
      return _ShareSheet(
        title: '分享接收设置',
        subtitle: '选择是否接收家人新分享的文字记录。照片和视频按每次分享时的授权单独管理。',
        icon: Icons.tune_rounded,
        action: OutlinedButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('完成'),
        ),
        children: [
          if (scopes.isEmpty) const Text('加入小家后即可设置接收。'),
          for (final scope in scopes)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.cottage_outlined, color: Leaf.green),
              title: Text(scope.name),
              subtitle: Text(scope.enabled ? '接收新分享' : '接收已暂停'),
              trailing: TextButton(
                onPressed: () {
                  selected = scope;
                  Navigator.pop(context, true);
                },
                child: Text(scope.enabled ? '暂停接收' : '开启接收'),
              ),
            ),
        ],
      );
    },
  );

  return selected;
}

Future<void> editShareReception(
  BuildContext context,
  IdentityRepository repo,
  String owner,
) async {
  final revision = IdentityRepository.sessionRevision.value;
  ModalRoute<bool>? route;
  void close() {
    final sheet = route;
    if (sheet != null && sheet.isActive) sheet.navigator?.removeRoute(sheet);
  }

  IdentityRepository.sessionRevision.addListener(close);
  String message;
  try {
    final board = await repo.authenticatedOwner(
      owner,
      (api, t) => api.lifeBoard(t),
    );
    if (!context.mounted ||
        revision != IdentityRepository.sessionRevision.value) {
      return;
    }
    final scope = await chooseLifeScope(
      context,
      board.scopes,
      owner,
      (sheet) => route = sheet,
    );
    if (scope == null ||
        scope.account != owner ||
        revision != IdentityRepository.sessionRevision.value) {
      return;
    }
    final request = LifeScope.fromJson({
      ...scope.toJson(),
      'enabled': !scope.enabled,
    });
    final result = await repo.authenticatedOwner(
      owner,
      (api, t) => api.changeLifeScope(request, t),
    );
    message = result.enabled ? '已开启接收' : '已暂停接收';
  } catch (_) {
    message = '暂时无法核对接收设置，请检查网络和设备授权';
  } finally {
    IdentityRepository.sessionRevision.removeListener(close);
  }
  if (context.mounted && revision == IdentityRepository.sessionRevision.value) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }
}

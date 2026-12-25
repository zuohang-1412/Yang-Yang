part of 'timeline.dart';

class _ArchiveRow extends StatelessWidget {
  const _ArchiveRow(this.entry, this.people, this.read);
  final Moment entry;
  final Map<String, String> people;
  final ArchiveReader? read;

  MomentKind get kind => switch (entry.kind) {
    '纪念日' => MomentKind.anniversary,
    '重要事件' => MomentKind.schedule,
    '照片' || '视频' || '影像' || '合影' => MomentKind.album,
    _ => MomentKind.fromName(entry.kind) ?? MomentKind.diary,
  };
  IconData get icon => switch (entry.kind) {
    '视频' => Icons.videocam_outlined,
    '往事归档' => Icons.folder_open_rounded,
    '成长' || '成长礼' => Icons.spa_outlined,
    '家庭回忆' => Icons.people_outline_rounded,
    _ => kind.icon,
  };
  bool get shared => entry.rights != '本人记录';
  Widget get mark => Mark(icon, tone: kind.tone, tint: kind.tint);

  @override
  Widget build(BuildContext context) {
    final e = entry;
    final byline = [
      if (e.person != 'self' || shared) people[e.person] ?? e.label,
      if (shared) e.rights,
    ].join(' · ');
    final date = DateTime.tryParse(e.day);
    return RecordLink(
      identity: (e.recordId, e.person, e.day, e.title, e.kind, e.rights),
      row: (open) => InkWell(
        onTap: open,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 11, 8, 11),
          child: Row(
            children: [
              SizedBox.square(dimension: 36, child: FittedBox(child: mark)),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      e.title,
                      style: Leaf.title.copyWith(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (byline.isNotEmpty)
                      Text(
                        byline,
                        style: Leaf.caption.copyWith(fontSize: 13),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                  ],
                ),
              ),
              if (e.clock != null)
                Padding(
                  padding: const EdgeInsets.only(left: 6),
                  child: Text(
                    e.clock!,
                    style: Leaf.caption.copyWith(fontSize: 13),
                  ),
                ),
              const Icon(
                Icons.chevron_right_rounded,
                size: 19,
                color: Leaf.soft,
              ),
            ],
          ),
        ),
      ),
      detail: (_) => Scaffold(
        appBar: AppBar(title: const Text('档案详情')),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(18),
            children: [
              Row(
                children: [
                  mark,
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          e.category,
                          style: Leaf.title.copyWith(fontSize: 17),
                        ),
                        Text(
                          [
                            if (date == null)
                              '日期待核对'
                            else
                              '${_month(date)} ${date.day} 日  ${_weekday(date)}',
                            ?e.clock,
                          ].join('  '),
                          style: Leaf.caption,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              Surface(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(e.title, style: Leaf.title),
                    if (e.person != 'self' || e.tags.isNotEmpty || shared)
                      Text(
                        {
                          if (e.person != 'self' || shared)
                            people[e.person] ?? e.label,
                          for (final id in e.tags.keys) people[id]!,
                        }.join('、'),
                        style: Leaf.caption,
                      ),
                    if (!shared && e.recordId != null && read != null)
                      _LocalContent(e, read!),
                  ],
                ),
              ),
              if (shared) ...[
                const SizedBox(height: 16),
                Note(
                  Icons.people_outline_rounded,
                  '下载原件需回到分享来源核验，导出和转交须分别授权。',
                  title: '家人分享 · ${e.rights}',
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Load only the selected local record. Shared rows never have a local ID.
class _LocalContent extends StatefulWidget {
  const _LocalContent(this.entry, this.read);
  final Moment entry;
  final ArchiveReader read;

  @override
  State<_LocalContent> createState() => _LocalContentState();
}

class _LocalContentState extends State<_LocalContent> {
  late final data = widget.read(widget.entry.recordId!);
  final revision = IdentityRepository.sessionRevision.value;
  final revoked = ValueNotifier(false);
  bool playing = false;
  bool active() =>
      mounted &&
      !revoked.value &&
      revision == IdentityRepository.sessionRevision.value;

  @override
  void dispose() {
    revoked.value = true;
    if (!playing) revoked.dispose();
    super.dispose();
  }

  Future<void> play(String owner) async {
    if (playing || !active()) return;
    playing = true;
    try {
      await readClip(owner, widget.entry.recordId!, active, (url) async {
        if (!active()) return;
        await videoViewer(
          context,
          url,
          active,
          false,
          () async => active(),
          revoked: revoked,
        );
      });
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('本机视频暂时无法播放')));
      }
    } finally {
      playing = false;
      if (!mounted) revoked.dispose();
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: data,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        return const LinearProgressIndicator();
      }
      final row = snapshot.data;
      if (row == null || !active()) {
        return const Text('这条记录已不可用', style: Leaf.caption);
      }
      final body = (row['body'] as String?)?.trim() ?? '';
      final unnamed = ((row['title'] as String?)?.trim() ?? '').isEmpty;
      final preview = widget.entry.title;
      final content = unnamed && body.startsWith('$preview\n')
          ? body.substring(preview.length).trimLeft()
          : body;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (content.isNotEmpty &&
              !(unnamed && (body == preview || preview.endsWith(' · $body'))))
            Padding(
              padding: const EdgeInsets.only(top: 14),
              child: Text(
                content,
                style: const TextStyle(
                  fontSize: 17,
                  height: 1.7,
                  color: Leaf.ink,
                ),
              ),
            ),
          if (row['place'] case final String place)
            if (place.isNotEmpty) Text(place, style: Leaf.caption),
          if (row['photo'] != null || row['photoHash'] != null)
            Padding(
              padding: const EdgeInsets.only(top: 14),
              child: StoryPhoto(
                photo: row['photo'],
                digest: row['photoHash'],
                active: active,
              ),
            ),
          if (row['video'] != null)
            TextButton.icon(
              onPressed: () => play(row['author']),
              icon: const Icon(Icons.play_circle_outline),
              label: const Text('播放视频'),
            ),
        ],
      );
    },
  );
}

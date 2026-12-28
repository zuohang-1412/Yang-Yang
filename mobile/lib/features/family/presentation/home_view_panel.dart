import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../../identity/data/identity_repository.dart';

class HomeViewPanel extends StatefulWidget {
  const HomeViewPanel(this.home, this.owner, this.repo, {super.key});
  final LocalFamily home;
  final String owner;
  final IdentityRepository repo;
  @override
  State<HomeViewPanel> createState() => _Panel();
}

class _Panel extends State<HomeViewPanel> with WidgetsBindingObserver {
  final revision = IdentityRepository.sessionRevision.value;
  Timer? monitor;
  static const limit = Duration(seconds: 3);
  int epoch = 0;
  bool busy = false, failed = false;
  HomeView? view;
  final images = <String, MemoryImage>{};
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(clear);
  }

  void reset() {
    monitor?.cancel();
    epoch++;
    for (final image in images.values) {
      image.evict();
    }
    images.clear();
    view = null;
    busy = failed = false;
  }

  void clear() => setState(reset);
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) clear();
  }

  @override
  void dispose() {
    IdentityRepository.sessionRevision.removeListener(clear);
    WidgetsBinding.instance.removeObserver(this);
    reset();
    super.dispose();
  }

  Future<void> load([String? original]) async {
    final h = widget.home;
    setState(() {
      reset();
      busy = true;
    });
    final ticket = epoch;
    bool valid() =>
        mounted &&
        epoch == ticket &&
        revision == IdentityRepository.sessionRevision.value;
    try {
      await widget.repo.authenticated((api, token) async {
        if (!valid()) return;
        final scope = PhotoScope(family: h.familyId, member: h.member);
        final data = await api.homeView(scope, token).timeout(limit);
        if (!valid() ||
            data.family != h.familyId ||
            data.member != h.member ||
            data.owner != widget.owner) {
          return;
        }
        final loaded = <String, MemoryImage>{};
        for (final p in data.photos) {
          final full = original == p.asset && p.access == 'original';
          final file = await api
              .readPhotoFile(
                PhotoRead(
                  family: h.familyId,
                  member: h.member,
                  asset: p.asset,
                  version: p.version,
                  kind: full ? 'original' : 'preview',
                ),
                token,
              )
              .timeout(limit);
          if (!valid()) return;
          final bytes = base64Decode(file.data);
          if (bytes.length != file.size ||
              sha256.convert(bytes).toString() != file.digest ||
              (full && file.digest != p.digest)) {
            throw const FormatException();
          }
          loaded[p.asset] = MemoryImage(bytes);
        }
        if (!valid()) return;
        final snapshot = jsonEncode(data.toJson());
        Future<bool> unchanged() async {
          final next = await widget.repo
              .authenticated((client, key) async {
                if (key != token || !valid()) return false;
                return jsonEncode(
                      (await client.homeView(scope, key)).toJson(),
                    ) ==
                    snapshot;
              })
              .timeout(limit);
          return next && valid();
        }

        if (!await unchanged()) {
          if (valid()) failed = true;
          return;
        }
        if (!valid()) return;
        monitor = Timer.periodic(const Duration(seconds: 4), (_) async {
          if (!valid()) return;
          try {
            if (await unchanged()) return;
          } on Exception {
            // A lost connection cannot extend an earlier authorization.
          }
          if (valid()) {
            setState(() {
              reset();
              failed = true;
            });
          }
        });
        images.addAll(loaded);
        view = data;
      });
    } on Exception {
      if (valid()) failed = true;
    } finally {
      if (valid()) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (revision != IdentityRepository.sessionRevision.value) {
      return const SizedBox.shrink();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextButton(
          onPressed: busy ? null : () => load(),
          child: const Text('核对并查看本家家书、相册和账本'),
        ),
        if (busy) const Text("正在核对本家权限…"),
        if (failed) const Text('未能核对权限，请联网重试。'),
        if (view case final data?) ...[
          Text('我的档案号 · ${data.profileNumber}'),
          if (data.letters.isEmpty &&
              data.photos.isEmpty &&
              data.expenses.isEmpty)
            const Text('本家暂无可查看的内容'),
          for (final l in data.letters) ...[
            const Text('家书 · 仅预览'),
            if (l.author.isNotEmpty) Text('原作者 · ${l.author}'),
            Text(l.text),
          ],
          for (final p in data.photos) ...[
            Image(
              image: images[p.asset]!,
              key: ValueKey(p.asset),
              semanticLabel: '本家照片',
            ),
            if (p.access == 'original')
              TextButton(
                onPressed: () => load(p.asset),
                child: const Text('查看原图'),
              ),
          ],
          for (final e in data.expenses)
            Text('${e.label} · ¥${(e.cents / 100).toStringAsFixed(2)}'),
          TextButton(onPressed: clear, child: const Text('收起本家内容')),
        ],
      ],
    );
  }
}

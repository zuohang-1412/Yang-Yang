import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart' show openFile;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:uuid/uuid.dart';

import 'anniversary.dart';
import 'archive_marks.dart';
import 'archive_package.dart' show shareArchive, archiveRecovery;
import 'diary_store.dart';
import 'exit_package.dart';
import 'identity/data/identity_repository.dart';

@visibleForTesting
Future<void> Function(File, String)? exitDelivery;
@visibleForTesting
Future<Uint8List> Function()? exitPicker;

class ExitReader extends StatelessWidget {
  const ExitReader({super.key});
  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: () async {
      String result;
      try {
        final Uint8List bytes;
        if (exitPicker != null) {
          bytes = await exitPicker!();
        } else {
          final file = await openFile();
          if (file == null) return;
          if (await file.length() > exitLimit + 1024 * 1024) {
            throw const FormatException();
          }
          bytes = await file.readAsBytes();
        }
        result = describeExit(await inspectExit(bytes));
      } catch (_) {
        result = '清单缺失、损坏或文件过大，未能核验。$exitHelp';
      }
      if (context.mounted) {
        await showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('离线核验迁出包'),
            content: SingleChildScrollView(child: Text(result)),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('关闭核验'),
              ),
            ],
          ),
        );
      }
    },
    child: const Text('离线核验迁出包'),
  );
}

Future<void> _local(
  ExitPackage pack,
  IdentityRepository repo,
  bool Function() active,
) async {
  final owner = pack.owner;
  void add(String id, String kind, Object value) =>
      pack.add(id, kind, utf8.encode(jsonEncode(value)));
  add('local', '本机资料', jsonDecode((await repo.localProfile(owner)).encode()));
  for (final day in await specialDays(owner)) {
    add('day-${day.id}', '纪念日', day.toJson());
  }
  for (final todo in await todoRows(owner)) {
    add('todo-${todo.id}', '待办', {
      'title': todo.title,
      'due': todo.due,
      'state': todo.state,
    });
  }
  final inventory = await localInventory(owner, () async => active());
  for (final item in inventory.items) {
    add('stock-${item["id"]}', '物品', item);
  }
  final marks = ArchiveMarks(owner);
  await marks.load();
  await marks.sync(repo);
  final first = await archiveSources(owner, marks, active);
  final media = <String, Uint8List>{};
  final sources = pack.scan
      ? first
      : await archiveSources(
          owner,
          marks,
          active,
          selected: first.map((e) => e.id).where(pack.includes).toSet(),
          media: media,
        );
  for (final e in sources) {
    if (e.kind == ArchiveKind.diary) {
      add(e.id, '日记', {'date': e.date, 'body': e.body});
    } else {
      final photo = e.kind == ArchiveKind.photo;
      final bytes = media[e.id];
      pack.add(
        e.id,
        photo ? '照片' : '视频',
        bytes,
        format: photo ? (bytes?.first == 137 ? 'png' : 'jpg') : 'mp4',
      );
    }
  }
}

class ServiceExit extends StatefulWidget {
  const ServiceExit(this.repo, this.owner, {super.key});
  final IdentityRepository repo;
  final String owner;
  @override
  State<ServiceExit> createState() => _ServiceExitState();
}

class _ServiceExitState extends State<ServiceExit> {
  bool busy = false;
  String status = '';
  final revision = IdentityRepository.sessionRevision.value;
  bool active() =>
      mounted && revision == IdentityRepository.sessionRevision.value;
  void show(String text) {
    if (active()) setState(() => status = text);
  }

  Future<void> run(String section, {bool choose = false}) async {
    if (busy) return;
    setState(() => busy = true);
    final repo = widget.repo, owner = widget.owner;
    Set<String>? selected;
    Directory? temp;
    try {
      show('正在核对当前权限');
      final plan = await repo.exitBatch(owner, revision, section);
      await archiveRecovery;
      if (choose) {
        final scan = ExitPackage(section, owner, scan: true);
        for (final entry in plan.entries) {
          scan.add(entry.item, entry.kind, null);
        }
        if (section == 'personal') await _local(scan, repo, active);
        if (!mounted || !active()) return;
        final choice = <String>{};
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => ValueListenableBuilder(
            valueListenable: IdentityRepository.sessionRevision,
            builder: (_, v, child) => v != revision
                ? const AlertDialog(content: Text('请重新登录'))
                : StatefulBuilder(
                    builder: (_, refresh) => AlertDialog(
                      title: const Text('选择本批资料'),
                      content: SizedBox(
                        width: 360,
                        child: ListView.builder(
                          shrinkWrap: true,
                          itemCount: scan.rows.length,
                          itemBuilder: (_, i) {
                            final row = scan.rows[i], id = row['id'] as String;
                            return CheckboxListTile(
                              title: Text('${row["kind"]} · $id'),
                              value: choice.contains(id),
                              onChanged: (v) => refresh(() {
                                if (v == true) {
                                  choice.add(id);
                                } else {
                                  choice.remove(id);
                                }
                              }),
                            );
                          },
                        ),
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(ctx),
                          child: const Text('取消'),
                        ),
                        TextButton(
                          onPressed: choice.isEmpty
                              ? null
                              : () => Navigator.pop(ctx, true),
                          child: const Text('生成本批'),
                        ),
                      ],
                    ),
                  ),
          ),
        );
        if (!active() || ok != true) {
          show('未交付');
          return;
        }
        selected = choice;
      }
      final pack = ExitPackage(section, owner, selected: selected);
      var remoteCount = 0;
      for (final entry in plan.entries) {
        if (!pack.includes(entry.item)) continue;
        remoteCount++;
        if (entry.size == 0) {
          pack.add(entry.item, entry.kind, null);
          continue;
        }
        if (!mounted || !active()) return;
        final data = await repo.exitPart(plan, section, entry, revision);
        pack.add(
          entry.item,
          entry.kind,
          utf8.encode(data),
          format: entry.kind.endsWith('样本') ? 'txt' : 'json',
        );
        show('已核对 ${pack.rows.length} / ${plan.entries.length}');
      }
      if (section == 'personal') await _local(pack, repo, active);
      if (selected != null && pack.rows.length != selected.length) {
        throw StateError('changed');
      }
      if (pack.rows.isEmpty) {
        show('当前没有可以迁出的家庭资料');
        return;
      }
      temp = await (await getTemporaryDirectory()).createTemp('yy-export-');
      final file = await File('${temp.path}/$section-${const Uuid().v4()}.zip')
          .writeAsBytes(pack.encode(), flush: true);
      final report = await inspectExit(await file.readAsBytes());
      if (!mounted || !active()) return;
      final note = describeExit(report);
      final accept = await showDialog<bool>(
        context: context,
        builder: (ctx) => ValueListenableBuilder(
          valueListenable: IdentityRepository.sessionRevision,
          builder: (_, value, child) => AlertDialog(
            title: Text(section == 'personal' ? '个人迁出清单' : '家庭迁出清单'),
            content: SingleChildScrollView(
              child: Text(
                value == revision
                    ? '明文 ZIP，请仅保存到本人可信位置。已交付的副本无法收回。\n$note'
                    : '会话变化，请重新登录',
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('取消'),
              ),
              if (value == revision)
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('复核并保存'),
                ),
            ],
          ),
        ),
      );
      if (!active() || accept != true) {
        show('未交付');
        return;
      }
      if (section == 'personal') {
        final fresh = ExitPackage(section, owner, selected: selected);
        await _local(fresh, repo, active);
        if (jsonEncode(
              fresh.rows.map((r) => {...r}..remove('path')).toList(),
            ) !=
            jsonEncode(
              pack.rows
                  .skip(remoteCount)
                  .map((r) => {...r}..remove('path'))
                  .toList(),
            )) {
          throw StateError('changed');
        }
      }
      await repo.exitBatch(owner, revision, section, stamp: plan.stamp);
      if (!mounted || !active()) return;
      if (exitDelivery != null) {
        await exitDelivery!(file, section);
      } else {
        final box = context.findRenderObject() as RenderBox;
        await shareArchive(
          file,
          () => SharePlus.instance.share(
            ShareParams(
              files: [XFile(file.path)],
              sharePositionOrigin: box.localToGlobal(Offset.zero) & box.size,
            ),
          ),
        );
      }
      show('请在目标位置核验，未确认异机备份。\n$note');
    } on RangeError {
      show('资料超过本次包容量，请用下方选批按钮减少本批资料。$exitHelp');
    } catch (_) {
      show('迁出未确认，请联网重试并重新核权。$exitHelp');
    } finally {
      if (active()) setState(() => busy = false);
      if (temp != null) await temp.delete(recursive: true);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Text(
        '停服演练 · 模拟 2027 年 6 月 30 日 18:00（北京时间）停止服务。请提前分别保存两包，在空白设备登录页离线核验。正式通知时限上线前核定。',
      ),
      const Text(
        '个人含获准成长礼、本人日程与账目、资料、云样本（含隔离）、本机日记与影像、纪念日、待办和物品。家庭含本人素材、获准导出的记录与本人分享引用。仅查看、同步或下载的内容不导出。引用不能代替原件。',
      ),
      const Text(exitHelp),
      for (final s in ['personal', 'family'])
        OutlinedButton(
          onPressed: busy ? null : () => run(s),
          child: Text(s == 'personal' ? '迁出个人资料' : '迁出家庭资料'),
        ),
      for (final s in ['personal', 'family'])
        TextButton(
          onPressed: busy ? null : () => run(s, choose: true),
          child: Text(s == 'personal' ? '选批迁出个人资料' : '选批迁出家庭资料'),
        ),
      if (status.isNotEmpty) Text(status),
      const ExitReader(),
    ],
  );
}

import 'diary_store.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:material_ui/material_ui.dart';

import 'identity/data/identity_repository.dart';

class Diary extends ConsumerStatefulWidget {
  const Diary({super.key});
  @override
  ConsumerState<Diary> createState() => _DiaryState();
}

class _DiaryState extends ConsumerState<Diary> {
  final body = TextEditingController(), subject = TextEditingController();
  final revision = IdentityRepository.sessionRevision.value;
  String? owner;
  String status = '正在打开…';
  bool date = false, backup = false, busy = false;
  List<Map<String, dynamic>> entries = [];
  @override
  void initState() {
    super.initState();
    IdentityRepository.sessionRevision.addListener(lock);
    load();
  }

  void lock() {
    body.clear();
    subject.clear();
    setState(() {
      owner = null;
      entries = [];
      status = '账号已变化，请重新打开';
    });
  }

  @override
  void dispose() {
    IdentityRepository.sessionRevision.removeListener(lock);
    body.dispose();
    subject.dispose();
    super.dispose();
  }

  bool get active =>
      mounted && revision == IdentityRepository.sessionRevision.value;
  Future<void> load() async {
    try {
      final id = await ref.read(identityProvider).diaryOwner();
      if (id == null) {
        if (active) setState(() => status = '请先联网登录或进入账号核验身份');
        return;
      }
      final rows = await diaryRows(id);
      if (active) {
        setState(() {
          owner = id;
          entries = rows;
          status = '';
        });
      }
    } catch (_) {
      if (active) setState(() => status = '无法打开日记，请稍后重试');
    }
  }

  Future<void> save() async {
    final id = owner;
    if (id == null || busy) return;
    if (body.text.trim().isEmpty) {
      setState(() => status = '写点内容再保存');
      return;
    }
    final entry = <String, dynamic>{
      'author': id,
      'subject': subject.text.trim().isEmpty ? '自己' : subject.text.trim(),
      'date': date,
      'body': body.text.trim(),
      'backup': backup,
      'time': DateTime.now().toIso8601String(),
    };
    setState(() => busy = true);
    try {
      if (await ref.read(identityProvider).diaryOwner() != id || !active) {
        if (active) lock();
        return;
      }
      final next = await diaryRows(id, append: entry);
      if (active) {
        setState(() {
          entries = next;
          body.clear();
          subject.clear();
          date = false;
          backup = false;
          status = '已加密保存在本机';
        });
      }
    } catch (_) {
      if (active) setState(() => status = '保存失败，请重试');
    } finally {
      if (active) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('私人日记')),
    body: ListView(
      padding: const EdgeInsets.all(20),
      children: [
        if (owner != null) ...[
          Text('作者 · $owner'),
          const Text('仅本人可见，本机加密保存。助手不会记住正文。'),
          SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: false, label: Text('记事')),
              ButtonSegment(value: true, label: Text('约会')),
            ],
            selected: {date},
            onSelectionChanged: busy
                ? null
                : (s) => setState(() => date = s.single),
          ),
          TextField(
            controller: subject,
            enabled: !busy,
            enableSuggestions: false,
            autocorrect: false,
            maxLength: 40,
            decoration: const InputDecoration(labelText: '记录对象（留空为自己）'),
          ),
          TextField(
            controller: body,
            enabled: !busy,
            enableSuggestions: false,
            autocorrect: false,
            minLines: 3,
            maxLines: 6,
            maxLength: 500,
            decoration: const InputDecoration(labelText: '正文'),
          ),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('本篇加入个人备份'),
            subtitle: const Text('仅记录选择，尚未上传。卸载前请留意数据丢失风险。'),
            value: backup,
            onChanged: busy ? null : (v) => setState(() => backup = v!),
          ),
          FilledButton(
            onPressed: busy ? null : save,
            child: const Text('保存到本机'),
          ),
        ],
        Text(status),
        for (final row in entries)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    "${row['time'].toString().substring(0, 10)} · ${row['date'] == true ? '约会' : '记事'} · ${row['subject']}",
                  ),
                  Text(row['body'] as String),
                  Text(
                    "作者 ${row['author']} · ${row['backup'] == true ? '个人备份待处理' : '仅本机'}",
                  ),
                ],
              ),
            ),
          ),
      ],
    ),
  );
}

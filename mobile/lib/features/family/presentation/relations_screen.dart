import 'package:yangyang/app/design.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../../../api/transport.dart';
import '../data/relations_repository.dart';
import '../domain/kinship.dart';
import 'relation_diagram.dart';

class RelationsScreen extends ConsumerStatefulWidget {
  const RelationsScreen({super.key, required this.familyId});
  final String familyId;
  @override
  ConsumerState<RelationsScreen> createState() => _RelationsScreenState();
}

class _RelationsScreenState extends ConsumerState<RelationsScreen> {
  RelationMap? _graph;
  String? _center, _error;
  bool _list = false, _busy = false;
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load({RelationMember? member, String? value}) async {
    if (_busy) return;
    final repo = ref.read(relationsProvider);
    setState(() {
      _busy = true;
      _error = null;
    });
    var saved = false;
    try {
      if (member != null) {
        await repo.save(_graph!, member, value!);
        saved = true;
      }
      final graph = await repo.load(widget.familyId);
      if (!mounted) return;
      _graph = graph;
      if (!graph.members.any((m) => m.memberRef == _center)) {
        _center = graph.members.singleWhere((m) => m.isMe).memberRef;
      }
      if (saved) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(value!.isEmpty ? '已清除个人备注' : '已保存个人备注')),
        );
      }
    } on ApiFailure catch (failure) {
      if (!mounted) return;
      if (failure.code == 'sign_in_required') {
        context.go('/');
        return;
      }
      if (failure.code != 'network' || saved) {
        _graph = null;
        _center = null;
      }
      _error = switch (failure.code) {
        'roster_changed' => '成员名单有变化，请刷新后重新核对。',
        'network' => saved ? '备注已保存，请重新连接后刷新。' : '网络连接中断，请刷新核对最新结果。',
        'family_unavailable' || 'member_unavailable' => '当前无法查看这些关系，请返回小家核对。',
        _ => '未能完成操作，请刷新重试。',
      };
      if (_scroll.hasClients) _scroll.jumpTo(0);
    } on PlatformException {
      _error = '请解锁设备后重试。';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _choose(RelationMap graph) async {
    final selection = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (context) => ListView(
        shrinkWrap: true,
        children: [
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text(
              '从谁的视角看称呼？',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
            ),
          ),
          for (final person in graph.members)
            ListTile(
              title: Text('选择${person.nickname}'),
              subtitle: Text(_hint(person)),
              trailing: person.memberRef == _center
                  ? const Icon(Icons.check)
                  : null,
              onTap: () => Navigator.pop(context, person.memberRef),
            ),
          const SizedBox(height: 26),
        ],
      ),
    );
    if (selection != null && mounted) setState(() => _center = selection);
  }

  String _hint(RelationMember p) {
    if (p.isMe) return '当前登录人';
    return switch (p.kind) {
      'child' => '孩子',
      'elder' => '长辈',
      _ =>
        _graph!.links.any(
              (link) =>
                  link.kind == 'partner' &&
                  (link.source == p.memberRef || link.target == p.memberRef),
            )
            ? '伴侣'
            : '家长',
    };
  }

  Future<void> _edit(RelationMember person) async {
    if (person.isMe || _busy) return;
    var label = person.personalLabel;
    final value = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text('给${person.nickname}的备注'),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '只在你查看这个家时显示。不会改变对方的昵称、关系、署名或权限。清空后保存可恢复原称呼。',
              style: TextStyle(height: 1.6),
            ),
            const SizedBox(height: 14),
            TextFormField(
              initialValue: label,
              autofocus: true,
              maxLength: 24,
              onChanged: (text) => label = text,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(labelText: '我的备注'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, label.trim()),
            child: const Text('保存备注'),
          ),
        ],
      ),
    );
    if (mounted && value != null && value != person.personalLabel) {
      await _load(member: person, value: value);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(relationsProvider);
    final graph = _graph;
    return Scaffold(
      appBar: AppBar(
        title: const Text('家庭关系'),
        backgroundColor: Colors.transparent,
        scrolledUnderElevation: 0,
        systemOverlayStyle: SystemUiOverlayStyle.dark,
        actions: [
          IconButton(
            onPressed: _busy ? null : () => _load(),
            tooltip: '刷新关系',
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: SingleChildScrollView(
          controller: _scroll,
          padding: const EdgeInsets.fromLTRB(18, 14, 18, 36),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 550),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_busy) const LinearProgressIndicator(),
                  if (_error case final message?)
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        message,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                  if (graph != null) ..._content(graph),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _content(RelationMap graph) {
    final me = graph.members.singleWhere((m) => m.isMe);
    final selected = graph.members.singleWhere((m) => m.memberRef == _center);
    final kin = Kinship(graph);
    Widget tile(RelationMember member) {
      final title = kin.title(selected.memberRef, member);
      final label = member.personalLabel;
      final accent = member.memberRef == selected.memberRef;
      return Material(
        key: ValueKey('relation-${member.memberRef}'),
        borderRadius: BorderRadius.circular(16),
        color: accent ? Leaf.green : Colors.white,
        child: InkWell(
          onTap: member.isMe || _busy ? null : () => _edit(member),
          borderRadius: BorderRadius.circular(16),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: _list ? 18 : 7,
              vertical: 12,
            ),
            child: DefaultTextStyle(
              style: TextStyle(
                color: accent ? Colors.white : const Color(0xFF203F31),
                fontSize: 16,
                height: 1.35,
              ),
              child: Flex(
                direction: _list ? Axis.horizontal : Axis.vertical,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (!_list) ...[
                    CircleAvatar(
                      radius: 17,
                      backgroundColor: accent
                          ? Colors.white
                          : member.kind == 'child'
                          ? Leaf.cream
                          : Leaf.mint,
                      child: Icon(
                        member.kind == 'child'
                            ? Icons.face_rounded
                            : member.kind == 'elder'
                            ? Icons.spa_outlined
                            : Icons.person_outline_rounded,
                        size: 20,
                        color: member.kind == 'child' ? Leaf.ochre : Leaf.green,
                      ),
                    ),
                    const SizedBox(height: 5),
                  ],
                  if (_list)
                    Expanded(
                      child: Text(
                        member.nickname,
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                    )
                  else
                    Text(
                      member.nickname,
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                  if (!_list) const SizedBox(height: 4),
                  if (label.isEmpty && _list)
                    Flexible(child: Text(title, textAlign: TextAlign.center))
                  else if (label.isEmpty)
                    Text(title, textAlign: TextAlign.center)
                  else if (_list)
                    Flexible(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(label),
                          Text(
                            '称呼 · $title',
                            style: const TextStyle(fontSize: 13),
                          ),
                        ],
                      ),
                    )
                  else ...[
                    Text(label, textAlign: TextAlign.center),
                    Text(
                      '称呼 · $title',
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 12),
                    ),
                  ],
                  if (_list && !member.isMe)
                    Padding(
                      padding: const EdgeInsets.only(left: 12),
                      child: Icon(
                        Icons.edit_outlined,
                        size: 16,
                        color: accent ? Colors.white : null,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return [
      Landscape(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              graph.name,
              style: const TextStyle(fontSize: 26, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 6),
            Text(
              '登录人 · ${me.nickname}',
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
            ),
          ],
        ),
      ),
      const SizedBox(height: 12),
      OutlinedButton.icon(
        onPressed: _busy ? null : () => _choose(graph),
        icon: const Icon(Icons.swap_horiz_rounded),
        label: Text('以${selected.nickname}为中心'),
      ),
      if (!selected.isMe) ...[
        const SizedBox(height: 8),
        const Text('切换视角只改变称呼。操作和权限仍属于登录人。', style: Leaf.caption),
      ],
      const SizedBox(height: 18),
      SegmentedButton<bool>(
        segments: const [
          ButtonSegment(value: false, label: Text('关系图')),
          ButtonSegment(value: true, label: Text('成员列表')),
        ],
        selected: {_list},
        onSelectionChanged: (v) => setState(() => _list = v.single),
      ),
      const SizedBox(height: 16),
      if (_list)
        for (final member in graph.members)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: tile(member),
          )
      else
        RelationDiagram(
          key: const ValueKey('family-graph'),
          graph: graph,
          center: selected.memberRef,
          tile: tile,
        ),
      const SizedBox(height: 12),
      const Text(
        '点击其他家人可添加个人备注。只展示已确认的关系。',
        style: TextStyle(height: 1.6, color: Color(0xFF526754)),
      ),
    ];
  }
}

import 'package:yangyang/app/design.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../../../api/client.g.dart';
import '../../../api/transport.dart';
import '../data/child_registration_repository.dart';
import 'profile_review.dart';

class ChildRegistrationScreen extends ConsumerStatefulWidget {
  const ChildRegistrationScreen({required this.home, super.key});
  final FamilyOverview? home;
  @override
  ConsumerState<ChildRegistrationScreen> createState() =>
      _ChildRegistrationScreenState();
}

class _ChildRegistrationScreenState
    extends ConsumerState<ChildRegistrationScreen> {
  late FamilyOverview? _home = widget.home;
  List<ChildSummary> get _children =>
      _home?.children.where((c) => c.parentNickname.isNotEmpty).toList() ??
      const [];
  final _nickname = TextEditingController();
  String? _role;
  String? _error;
  late bool _checkList = _children.isNotEmpty;
  String? _requestId;
  DateTime? _birthday;
  bool _agreed = false;
  String get _name => _nickname.text.trim();
  String get _date => _birthday?.toIso8601String().split('T').first ?? '';
  String get _relation => _role == 'mother' ? '妈妈' : '爸爸';
  final _scroll = ScrollController();

  void _top() {
    FocusScope.of(context).unfocus();
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  bool _busy = false;
  bool _changed = false;
  bool _uncertain = false;
  bool _invite = false;
  final _selected = <String>{};
  ProfileReview? _comparison;
  Profile get _partner =>
      _home!.members.singleWhere((m) => m.relation == 'partner').profile;

  @override
  void dispose() {
    _scroll.dispose();
    _nickname.dispose();
    super.dispose();
  }

  void _reset() {
    _comparison = null;
    _selected.clear();
    _checkList = true;
    _agreed = false;
    _invite = false;
    _requestId = null;
    _uncertain = false;
  }

  Future<void> _run(
    Future<void> Function(ChildRegistrationRepository) action,
  ) async {
    if (_busy) return;
    setState(() {
      _error = null;
      _busy = true;
    });
    final repo = ref.read(childRegistrationProvider);
    try {
      try {
        await action(repo);
      } on ApiFailure catch (e) {
        if (!mounted) return;
        if (e.code != 'roster_changed' || _home == null) rethrow;
        _reset();
        _changed = true;
        _home = await repo.reload(_home!.familyId);
        if (mounted) _top();
      }
    } on ApiFailure catch (e) {
      if (!mounted) return;
      if (e.code == 'sign_in_required') {
        context.go('/');
        return;
      }
      if (e.code == 'existing_home') {
        context.pop(true);
        return;
      }
      _uncertain = e.code == 'network' && _requestId != null;
      _error = switch (e.code) {
        'child_confirmation_unavailable' => '暂时无法添加孩子，请稍后再试。',
        'partner_unavailable' => '请核对家长是否已成年并结束代管。',
        'family_unavailable' => '当前账号无法添加孩子，请返回小家核对成员权限。',
        'network' =>
          _uncertain ? '还没收到添加结果。请联网后重试，或返回小家刷新查看。' : '暂时无法连接，请稍后再试。',
        'request_conflict' => '资料有变化，请返回小家刷新后核对。',
        _ => '暂时无法添加孩子，请核对资料后再试。',
      };
    } on PlatformException {
      _error = '请解锁设备后重试。';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showProfiles(List<String> refs) => _run((repo) async {
    final checked = await repo.review(_home!, refs);
    if (mounted) _comparison = checked;
  });

  Future<void> _anotherChild() async {
    if (_children.isNotEmpty) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: const Text('确定是另一个孩子吗？'),
          content: const Text('请确认孩子还没建档。双胞胎即使同名，也要分别建档。', style: _note),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('为另一个孩子建档'),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;
    }
    _top();
    setState(() {
      _checkList = false;
      _changed = false;
      _error = null;
    });
  }

  Future<void> _pickBirthday() async {
    FocusScope.of(context).unfocus();
    final today = DateTime.now();
    final day = await showDatePicker(
      context: context,
      firstDate: DateTime(1900),
      lastDate: today,
      initialDate: _birthday ?? today,
      helpText: '选择出生日期',
      cancelText: '取消',
      confirmText: '确定',
    );
    if (mounted && day != null) setState(() => _birthday = day);
  }

  void _review() {
    _top();
    setState(() {
      _error = _name.isEmpty
          ? '请填写孩子的小名。'
          : _name.runes.length > 24
          ? '小名最多 24 个字。'
          : _role == null
          ? '请选择你是孩子的妈妈还是爸爸。'
          : null;
      if (_error != null) return;
      _requestId = const Uuid().v4();
      _agreed = false;
    });
  }

  void _edit() {
    _top();
    setState(() {
      _requestId = null;
      _error = null;
      _agreed = false;
    });
  }

  Future<void> _submit() async {
    if (!_agreed || _requestId == null || _busy) return;
    await _run((repo) async {
      final result = await repo.register(
        ConfirmedChild(
          requestId: _requestId!,
          nickname: _name,
          parentRole: _role!,
          guardianConsent: _agreed,
          birthday: _date,
        ),
        home: _home,
        recipient: _invite ? _partner : null,
      );
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(
                _invite
                    ? '已添加${result.nickname}，亲子邀请已发出'
                    : '已将${result.nickname}添加到小家',
              ),
            ),
          );
        context.pop(true);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(childRegistrationProvider);
    final reviewing = _requestId != null;
    return Scaffold(
      appBar: AppBar(
        title: Text(reviewing ? '确认添加孩子' : '添加孩子'),
        leading: reviewing && !_uncertain
            ? BackButton(onPressed: _busy ? () {} : _edit)
            : null,
        scrolledUnderElevation: 0,
        backgroundColor: Colors.transparent,
        systemOverlayStyle: SystemUiOverlayStyle.dark,
      ),
      body: SafeArea(
        top: false,
        child: SingleChildScrollView(
          controller: _scroll,
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_comparison case final review?)
                    ProfileReviewPanel(
                      review: review,
                      children: _children,
                      cancel: () => setState(() => _comparison = null),
                      reuse: (ref) => context.pop(ref),
                    )
                  else if (_checkList)
                    ..._existing()
                  else if (reviewing)
                    ..._summary()
                  else
                    ..._details(),
                  if (_busy) const LinearProgressIndicator(),
                  if (_error != null && (_checkList || reviewing)) _warning(),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _warning() => Semantics(
    liveRegion: true,
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Text(
        _error!,
        style: const TextStyle(color: Leaf.clay, fontSize: 15),
      ),
    ),
  );

  List<Widget> _existing() => [
    Text(_home?.name ?? '我的小家', style: Leaf.caption),
    const SizedBox(height: 8),
    Text(_changed ? '成员名单已更新，请重新核对' : '家里已有的孩子', style: _title),
    const SizedBox(height: 8),
    const Text('如果是同一个孩子，请沿用已有档案。', style: _note),
    const SizedBox(height: 16),
    if (_children.length > 2) const Text('请勾选两份需要核对的档案。', style: _note),
    for (final (index, child) in _children.indexed)
      Container(
        decoration: BoxDecoration(
          color: const Color(0xFFE6EEDC),
          borderRadius: BorderRadius.circular(18),
        ),
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                if (_children.length > 2)
                  Checkbox(
                    value: _selected.contains(child.childRef),
                    semanticLabel: '核对档案 ${index + 1}',
                    onChanged:
                        _busy ||
                            (_selected.length >= 2 &&
                                !_selected.contains(child.childRef))
                        ? null
                        : (value) => setState(() {
                            if (value == true) {
                              _selected.add(child.childRef);
                            } else {
                              _selected.remove(child.childRef);
                            }
                          }),
                  ),
                Expanded(
                  child: Text(
                    '${child.nickname} · 档案 ${index + 1}',
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
            Text(
              '${child.parentNickname}是${child.parentRole == 'mother' ? '妈妈' : '爸爸'}',
              style: _note,
            ),
            TextButton(
              onPressed: _busy ? null : () => _showProfiles([child.childRef]),
              child: Text('沿用档案 ${index + 1}'),
            ),
          ],
        ),
      ),
    if (_children.length >= 2)
      OutlinedButton(
        onPressed: _busy || (_children.length > 2 && _selected.length != 2)
            ? null
            : () => _showProfiles([
                for (final child in _children)
                  if (_children.length == 2 ||
                      _selected.contains(child.childRef))
                    child.childRef,
              ]),
        child: const Text('核对两份档案'),
      ),
    const SizedBox(height: 22),
    FilledButton(
      onPressed: _busy ? null : _anotherChild,
      child: Text(_changed ? '仍要新建' : '添加另一个孩子'),
    ),
    TextButton(
      onPressed: _busy ? null : () => context.pop(true),
      child: const Text('已有孩子'),
    ),
  ];

  Widget _banner(String title, String subtitle) => Surface(
    color: Leaf.mint,
    child: Row(
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(16),
          child: Image.asset(
            'assets/avatar_dou.png',
            width: 56,
            height: 56,
            fit: BoxFit.cover,
            excludeFromSemantics: true,
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: Leaf.title),
              const SizedBox(height: 3),
              Text(subtitle, style: Leaf.caption),
            ],
          ),
        ),
      ],
    ),
  );

  List<Widget> _details() => [
    _banner(
      _home?.name ?? '为孩子建家',
      _home == null ? '确认添加后，你和孩子就有了一个小家。' : '已有档案？请联系家人沿用。',
    ),
    const SizedBox(height: 16),
    Surface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('孩子的小名', style: Leaf.title),
          const SizedBox(height: 10),
          TextField(
            controller: _nickname,
            autocorrect: false,
            enableSuggestions: false,
            textInputAction: TextInputAction.done,
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
            decoration: const InputDecoration(hintText: '例如，豆豆'),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('出生日期（选填）'),
                  subtitle: _birthday == null ? null : Text(_date),
                  trailing: const Icon(Icons.calendar_today_outlined, size: 20),
                  onTap: _pickBirthday,
                ),
              ),
              if (_birthday != null)
                IconButton(
                  tooltip: '清除出生日期',
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () => setState(() => _birthday = null),
                ),
            ],
          ),
          const Divider(height: 23),
          const Text('我是孩子的', style: Leaf.title),
          const SizedBox(height: 10),
          Row(
            children: [
              for (final role in ['mother', 'father']) ...[
                if (role == 'father') const SizedBox(width: 12),
                Expanded(
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      backgroundColor: _role == role ? Leaf.mint : Colors.white,
                      side: BorderSide(
                        color: _role == role ? Leaf.green : Leaf.line,
                      ),
                    ),
                    onPressed: () => setState(() {
                      _role = role;
                      _error = null;
                    }),
                    child: Semantics(
                      selected: _role == role,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          if (_role == role)
                            const Padding(
                              padding: EdgeInsets.only(right: 6),
                              child: Icon(Icons.check_rounded, size: 18),
                            ),
                          Text(role == 'mother' ? '妈妈' : '爸爸'),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
          if (_error != null) _warning(),
        ],
      ),
    ),
    if (_home?.members.any((m) => m.relation == 'partner') ?? false) ...[
      const SizedBox(height: 12),
      Surface(
        padding: 2,
        child: CheckboxListTile(
          value: _invite,
          onChanged: (value) => setState(() => _invite = value ?? false),
          controlAffinity: ListTileControlAffinity.leading,
          title: const Text('同时邀请另一位家长'),
          subtitle: Text('请${_partner.nickname}确认亲子关系', style: Leaf.caption),
        ),
      ),
    ],
    const SizedBox(height: 20),
    FilledButton(onPressed: _review, child: const Text('下一步')),
    TextButton(
      onPressed: () => context.pop(),
      child: Text(_home == null ? '暂不建档' : '返回小家'),
    ),
  ];

  List<Widget> _summary() => [
    _banner(_name, '${_home?.name ?? '新建小家'} · 你是孩子的$_relation'),
    const SizedBox(height: 16),
    Surface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('家人能看到什么？', style: Leaf.title),
          if (_home != null)
            Text(
              '将$_name加入「${_home!.name}」，只在这个家庭建立档案。其他家庭的成员和权限不变。',
              style: _note,
            ),
          const SizedBox(height: 10),
          const Text('家人能看到小名和亲子关系。建档不会开通登录账号。', style: _note),
          if (_birthday != null) ...[
            const SizedBox(height: 12),
            Text('生日 $_date 不显示在家庭名单中。', style: _note),
          ],
          const Divider(height: 28),
          const Text('你是主要代管人', style: Leaf.title),
          const SizedBox(height: 8),
          const Text('共同代管需另行邀请，监护人身份需单独核实。', style: _note),
          if (_invite) ...[
            const Divider(height: 28),
            Text(
              '将邀请${_partner.nickname}（${_partner.yangyangId}）确认亲子关系。',
              style: _note,
            ),
          ],
        ],
      ),
    ),
    const SizedBox(height: 12),
    CheckboxListTile(
      contentPadding: EdgeInsets.zero,
      value: _agreed,
      onChanged: _busy || _uncertain
          ? null
          : (value) => setState(() => _agreed = value ?? false),
      controlAffinity: ListTileControlAffinity.leading,
      title: const Text('我已获得监护人同意，为孩子建立档案'),
    ),
    const SizedBox(height: 14),
    FilledButton(
      onPressed: _busy || !_agreed ? null : _submit,
      child: Text(
        _uncertain
            ? '重试同一请求'
            : _invite
            ? '确认添加并邀请'
            : '确认添加',
      ),
    ),
    if (!_uncertain)
      TextButton(onPressed: _busy ? null : _edit, child: const Text('返回修改')),
  ];
}

const _title = TextStyle(fontSize: 23, fontWeight: FontWeight.bold);
const _note = TextStyle(fontSize: 16, height: 1.55, color: Leaf.soft);

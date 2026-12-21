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
  RegistrationPermission? _consent;
  SoloChildRequest? _preview;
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
    _nickname.dispose();
    super.dispose();
  }

  void _reset() {
    _comparison = null;
    _selected.clear();
    _consent = null;
    _invite = false;
    _preview = null;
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
      if (e.code == 'registration_consent_required' ||
          e.code == 'family_unavailable') {
        _reset();
      }
      _error = switch (e.code) {
        'registration_consent_required' =>
          '没有可用的建档同意记录。请先完成监护核验，本地测试需准备一次模拟同意。',
        'family_unavailable' => '无法在这个家庭建档，请返回核对成员权限。',
        'network' => _uncertain ? '提交结果尚未确认，请重试同一请求或返回刷新小家。' : '暂时无法连接，请稍后重试。',
        _ => '未能完成建档，请核对输入或返回小家刷新。',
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

  Future<void> _check() async {
    if (_children.isNotEmpty) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: const Text('确定是另一个孩子吗？'),
          content: const Text(
            '双胞胎即使同名、生日相同，也应分别建档。请确认名单中还没有这个孩子。新档案不会复制其他孩子的关系、权限或记录。',
            style: _note,
          ),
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
    await _run((repo) async {
      final consent = await repo.check(_home);
      if (!mounted) return;
      _consent = consent;
      _changed = false;
    });
  }

  void _review() {
    FocusScope.of(context).unfocus();
    final name = _nickname.text.trim();
    if (name.isEmpty || name.runes.length > 24 || _role == null) {
      setState(() => _error = '请填写不超过 24 个字的小名，并选择你是妈妈还是爸爸。');
      return;
    }
    setState(() {
      _error = null;
      _preview = SoloChildRequest(
        requestId: const Uuid().v4(),
        consentId: _consent!.consentId,
        nickname: name,
        parentRole: _role!,
      );
    });
  }

  void _submit() => _run((repo) async {
    _uncertain = true;
    await repo.register(
      _preview!,
      home: _home,
      recipient: _invite ? _partner : null,
    );
    if (mounted) context.pop(true);
  });

  @override
  Widget build(BuildContext context) {
    ref.watch(childRegistrationProvider);
    final preview = _preview;
    return Scaffold(
      appBar: AppBar(
        title: const Text('添加孩子'),
        scrolledUnderElevation: 0,
        backgroundColor: Colors.transparent,
        systemOverlayStyle: SystemUiOverlayStyle.dark,
      ),
      body: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(22, 16, 22, 40),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 450),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Surface(
                    color: Leaf.mint,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(_home?.name ?? '从个人空间建家', style: Leaf.title),
                        const SizedBox(height: 12),
                        LinearProgressIndicator(
                          value: _consent == null
                              ? 1 / 3
                              : preview == null
                              ? 2 / 3
                              : 1,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          _consent == null
                              ? '第 1 步 · 核对档案'
                              : preview == null
                              ? '第 2 步 · 填写资料'
                              : '第 3 步 · 确认建档',
                          style: Leaf.caption,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  if (_comparison case final review?)
                    ProfileReviewPanel(
                      review: review,
                      children: _children,
                      cancel: () => setState(() => _comparison = null),
                      reuse: (ref) => context.pop(ref),
                    )
                  else if (_consent == null)
                    ..._existing()
                  else if (preview == null)
                    ..._details()
                  else
                    ..._summary(preview),
                  if (_busy) const LinearProgressIndicator(),
                  if (_error case final text?)
                    Semantics(
                      liveRegion: true,
                      child: Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: Text(
                          text,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _existing() => [
    Text(_changed ? '成员名单已更新，请重新核对' : '孩子已有档案吗？', style: _title),
    const SizedBox(height: 12),
    const Text('请先查看家中已有的孩子。孩子已在其他家庭建档或已有账号时，请沿用原档案，避免重复创建。', style: _note),
    const SizedBox(height: 18),
    if (_home == null)
      const Text('确认建档时才会创建小家。你和孩子共用这份家庭名单，孩子暂不开通账号。', style: _note)
    else if (_children.isEmpty)
      const Text('当前家庭还没有孩子档案。', style: _note),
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
    const Text('仅为首次建档的孩子新建。先核验本次监护同意，再填写小名。开发版仅使用虚构数据。', style: _note),
    const SizedBox(height: 18),
    FilledButton(
      onPressed: _busy ? null : _check,
      child: Text(_changed || _children.isNotEmpty ? '仍要新建' : '核验建档同意'),
    ),
    TextButton(
      onPressed: _busy ? null : () => context.pop(true),
      child: Text(
        _home == null
            ? '暂不建档'
            : _changed || _children.isNotEmpty
            ? '已有孩子'
            : '返回小家',
      ),
    ),
  ];

  List<Widget> _details() => [
    const Text('填写孩子的档案', style: _title),
    const SizedBox(height: 12),
    const Text('本次模拟建档同意已核验。只需填写小名，生日和头像以后再补。', style: _note),
    const SizedBox(height: 20),
    TextField(
      controller: _nickname,
      enabled: !_busy,
      autocorrect: false,
      enableSuggestions: false,
      decoration: const InputDecoration(labelText: '孩子的小名'),
    ),
    const SizedBox(height: 18),
    const Text('我是孩子的', style: _note),
    Wrap(
      spacing: 12,
      children: [
        for (final value in ['mother', 'father'])
          ChoiceChip(
            label: Text(value == 'mother' ? '妈妈' : '爸爸'),
            selected: _role == value,
            onSelected: _busy ? null : (_) => setState(() => _role = value),
          ),
      ],
    ),
    const SizedBox(height: 14),
    if (_home?.members.any((m) => m.relation == 'partner') ?? false)
      CheckboxListTile(
        value: _invite,
        onChanged: _busy
            ? null
            : (value) => setState(() => _invite = value ?? false),
        contentPadding: EdgeInsets.zero,
        controlAffinity: ListTileControlAffinity.leading,
        title: const Text('同时邀请另一位家长'),
        subtitle: Text(
          '${_partner.nickname} · ${_partner.yangyangId}\n仅邀请确认亲子关系。',
        ),
      ),
    const SizedBox(height: 18),
    FilledButton(onPressed: _busy ? null : _review, child: const Text('预览档案')),
  ];

  List<Widget> _summary(SoloChildRequest request) => [
    Text(_home == null ? '确认建家并添加孩子' : '确认新建档案', style: _title),
    const SizedBox(height: 18),
    Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: const Color(0xFFE6EEDC),
        borderRadius: BorderRadius.circular(22),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(request.nickname, style: _title),
          const SizedBox(height: 8),
          Text(
            '你是孩子的${request.parentRole == 'mother' ? '妈妈' : '爸爸'}，也是主要代管人。',
            style: _note,
          ),
        ],
      ),
    ),
    const SizedBox(height: 18),
    const Text(
      '家人能看到小名和你与孩子的关系。孩子将获得永久档案，不开通登录账号。另一位家长需另行确认，代管和监护资格分别核验。',
      style: _note,
    ),
    if (_invite)
      Text(
        '同时邀请 ${_partner.nickname}（${_partner.yangyangId}）确认亲子关系。',
        style: _note,
      ),
    const SizedBox(height: 20),
    FilledButton(
      onPressed: _busy ? null : _submit,
      child: Text(
        _uncertain
            ? '重试同一请求'
            : _invite
            ? '建档并发送邀请'
            : '确认建档',
      ),
    ),
    if (!_uncertain)
      TextButton(
        onPressed: _busy ? null : () => setState(() => _preview = null),
        child: const Text('返回修改'),
      ),
  ];
}

const _title = TextStyle(fontSize: 24, fontWeight: FontWeight.bold);
const _note = TextStyle(fontSize: 16, height: 1.6, color: Color(0xFF526754));

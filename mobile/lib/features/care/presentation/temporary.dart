import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../../../api/transport.dart';
import '../../identity/data/identity_repository.dart';
import 'care_form.dart';

class TemporaryCare extends StatefulWidget {
  const TemporaryCare(this.identity, {super.key, this.family});
  final String? family;
  final IdentityRepository identity;

  @override
  State<TemporaryCare> createState() => _TemporaryCareState();
}

class _TemporaryCareState extends State<TemporaryCare>
    with WidgetsBindingObserver {
  final scope = IdentityRepository.receiptScope.value;
  final session = IdentityRepository.sessionRevision.value;
  final id = TextEditingController();
  final code = TextEditingController();
  List<ManagedChild> children = [];
  TemporaryResult? result;
  Timer? timer;
  int generation = 0;
  bool busy = false;
  String message = '';
  bool get current =>
      mounted &&
      scope == IdentityRepository.receiptScope.value &&
      session == IdentityRepository.sessionRevision.value;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(clear);
    IdentityRepository.receiptScope.addListener(clear);
    load();
  }

  void clear() {
    generation++;
    busy = false;
    timer?.cancel();
    id.clear();
    code.clear();
    setState(() {
      result = null;
      children = [];
      message = '';
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      clear();
    }
    if (state == AppLifecycleState.resumed && current) load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(clear);
    IdentityRepository.receiptScope.removeListener(clear);
    timer?.cancel();
    id.dispose();
    code.dispose();
    super.dispose();
  }

  Future<void> load() async {
    final epoch = generation;
    try {
      final list = await widget.identity.authenticated(
        (api, t) => api.managedChildren(t),
      );
      if (current && epoch == generation) {
        setState(
          () => children = list.items
              .where(
                (c) => widget.family == null || c.familyId == widget.family,
              )
              .toList(),
        );
      }
    } on ApiFailure {
      if (current && epoch == generation) {
        setState(() => message = '暂时无法核验代管资格，请联网后重试。');
      }
    }
  }

  Future<void> submit([ManagedChild? child]) async {
    if (!current || busy) return;
    final epoch = generation;
    setState(() {
      busy = true;
      message = '';
    });
    try {
      if (child == null) {
        await widget.identity.authenticated(
          (api, t) => api.claimTemporary(CareCode(code: code.text.trim()), t),
        );
        if (mounted && current && epoch == generation) Navigator.pop(context);
        return;
      }
      final worker = id.text.trim();
      if (worker.isEmpty) {
        message = '请填写照护者本人的完整秧秧 ID';
        return;
      }
      final option = CareOption(
        familyId: child.familyId,
        familyName: child.familyName,
        rosterVersion: child.rosterVersion,
        childRef: child.childRef,
        childName: child.childName,
        childNumber: child.childNumber,
        recipients: [
          CareRecipient(
            memberRef: child.authorizationRef,
            nickname: '照护者',
            yangyangId: worker,
            role: 'temporary',
            invitationTail: '',
          ),
        ],
      );
      final draft = await Navigator.push<CareRequest>(
        context,
        MaterialPageRoute(builder: (_) => CareForm(child: option)),
      );
      if (!current || epoch != generation || draft == null) return;
      final invitation = await widget.identity.authenticated(
        (api, t) => api.inviteTemporary(
          TemporaryRequest.fromJson({...draft.toJson(), 'publicId': worker}),
          t,
        ),
      );
      if (!current || epoch != generation) return;
      result = invitation;
      timer = Timer(
        DateTime.parse(invitation.expiresAt).difference(DateTime.now()),
        () {
          if (current) {
            setState(() {
              result = null;
              message = '确认码已到期。请返回核对邀请状态。';
            });
          }
        },
      );
    } on ApiFailure {
      if (epoch != generation) return;
      message = '请核对本人账号、确认码、主要代管资格和时段，联网后重试。';
    } finally {
      if (current && epoch == generation) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('临时照护')),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          if (result case final sent?) ...[
            Text('仅交给 ${sent.invitation.recipientName} · ${id.text.trim()}'),
            Text(
              '确认码 ${sent.code}',
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            Text('${careTime(sent.expiresAt)} 前有效，仅可使用一次。对方还需核对范围并接受。'),
            FilledButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('返回照护权限'),
            ),
          ] else if (current) ...[
            const Text('月嫂或托育人员使用本人账号，不加入家庭。核对范围后可接受或拒绝，到期停止访问。'),
            TextField(
              controller: code,
              decoration: const InputDecoration(labelText: '12 位确认码'),
            ),
            FilledButton(
              onPressed: busy ? null : () => submit(),
              child: const Text('核对临时邀请'),
            ),
            if (children.isNotEmpty) ...[
              const Divider(height: 36),
              const Text('主要代管人发起 · 每次只授权一个孩子的一类记录'),
              TextField(
                controller: id,
                decoration: const InputDecoration(labelText: '照护者秧秧 ID'),
              ),
              for (final child in children)
                OutlinedButton(
                  onPressed: busy ? null : () => submit(child),
                  child: Text(
                    '${child.familyName} · 档案 ${child.childNumber} · ${child.childName}',
                  ),
                ),
            ],
            if (message.isNotEmpty) Text(message),
          ],
        ],
      ),
    ),
  );
}

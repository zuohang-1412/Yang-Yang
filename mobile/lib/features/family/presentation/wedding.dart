import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../../../app/design.dart';
import '../../anniversary.dart' show daysSince;
import '../../identity/data/identity_repository.dart';

class WeddingPage extends ConsumerStatefulWidget {
  const WeddingPage(this.family, this.partner, this.rosterVersion, {super.key});
  final String family;
  final Profile partner;
  final int rosterVersion;

  @override
  ConsumerState<WeddingPage> createState() => _WeddingPageState();
}

class _WeddingPageState extends ConsumerState<WeddingPage> {
  final day = TextEditingController();
  final label = TextEditingController();
  final revision = IdentityRepository.sessionRevision.value;
  WeddingState? state;
  String? relation;
  bool busy = false;
  String message = '';

  bool get current =>
      mounted && revision == IdentityRepository.sessionRevision.value;

  @override
  void initState() {
    super.initState();
    IdentityRepository.sessionRevision.addListener(clear);
    load();
  }

  void clear() {
    day.clear();
    label.clear();
    setState(() => state = null);
  }

  @override
  void dispose() {
    IdentityRepository.sessionRevision.removeListener(clear);
    day.dispose();
    label.dispose();
    super.dispose();
  }

  Future<void> load({bool confirm = false, bool rename = false}) async {
    if (busy || !current) return;
    final previous = state;
    final repo = ref.read(identityProvider);
    Future<T> guarded<T>(Future<T> Function(ApiClient, String) action) =>
        repo.authenticated((api, token) {
          if (!current) throw StateError('账号已变更');
          return action(api, token);
        });
    setState(() {
      busy = true;
      message = '';
    });
    try {
      if (rename) {
        await guarded(
          (api, token) => api.setMemberLabel(
            LabelChange(
              familyId: widget.family,
              memberRef: previous!.partnerRef,
              rosterVersion: previous.rosterVersion,
              label: label.text.trim(),
            ),
            token,
          ),
        );
        if (!current) return;
      }
      final next = await guarded(
        (api, token) => confirm
            ? api.confirmWedding(
                WeddingConfirmation(
                  familyId: widget.family,
                  relation: previous!.relation,
                  revision: previous.revision,
                  day: day.text.trim(),
                ),
                token,
              )
            : api.readWedding(
                HouseholdSelection(familyId: widget.family),
                token,
              ),
      );
      if (!current) return;
      if (next.familyId != widget.family ||
          next.partnerId != widget.partner.yangyangId ||
          next.rosterVersion != widget.rosterVersion ||
          (relation != null && next.relation != relation)) {
        clear();
        message = '家庭关系有变化，请重新进入';
        return;
      }
      relation = next.relation;
      if (!rename || next.status == 'confirmed') day.text = next.myDay;
      if (!confirm) label.text = next.label;
      setState(() {
        state = next;
        if (rename) message = '称呼已保存';
      });
    } catch (_) {
      if (current) {
        clear();
        message = '未能核对，请联网刷新。若关系有变化，请重新进入';
      }
    } finally {
      if (current) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(identityProvider);
    final data = state;
    return Scaffold(
      appBar: AppBar(title: const Text('共同领证日')),
      body: !current
          ? const Center(child: Text('账号已变更，请重新进入'))
          : ListView(
              padding: const EdgeInsets.all(20),
              children: [
                if (data != null)
                  Text('与${widget.partner.nickname}的家', style: Leaf.title),
                const SizedBox(height: 12),
                const Text(
                  '两人分别填写，日期一致后共同确认并锁定。无需补填相识日。原档案、署名、分享范围和私人纪念日保持原样。',
                ),
                if (busy) const LinearProgressIndicator(),
                if (data != null) ...[
                  const SizedBox(height: 24),
                  Text(switch (data.status) {
                    'confirmed' => '双方已确认 · ${data.myDay}',
                    'conflict' => '日期不一致，请和对方核对后重新填写',
                    'waiting' => '已提交，等待对方确认',
                    'requested' => '对方已提交，请独立填写',
                    _ => '尚未确认',
                  }, style: Leaf.title),
                  if (data.status != 'confirmed') ...[
                    TextField(
                      controller: day,
                      enabled: !busy,
                      decoration: const InputDecoration(
                        labelText: '领证日期',
                        hintText: 'YYYY-MM-DD',
                      ),
                    ),
                    FilledButton(
                      onPressed: busy
                          ? null
                          : () {
                              final text = day.text.trim();
                              if (daysSince(text, DateTime.now()) == null) {
                                setState(
                                  () => message = '请输入有效的领证日期，如 2020-05-20',
                                );
                                return;
                              }
                              load(confirm: true);
                            },
                      child: const Text('确认我的日期'),
                    ),
                  ],
                  const SizedBox(height: 24),
                  TextField(
                    controller: label,
                    enabled: !busy,
                    maxLength: 24,
                    decoration: const InputDecoration(
                      labelText: '我对对方的称呼',
                      helperText: '仅自己可见，与家庭关系备注同步，留空可清除',
                    ),
                  ),
                  OutlinedButton(
                    onPressed: busy ? null : () => load(rename: true),
                    child: const Text('保存称呼'),
                  ),
                ],
                if (message.isNotEmpty) Text(message),
                TextButton(
                  onPressed: busy ? null : () => load(),
                  child: const Text('刷新确认状态'),
                ),
              ],
            ),
    );
  }
}

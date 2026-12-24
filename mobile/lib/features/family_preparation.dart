import 'package:material_ui/material_ui.dart';

import 'diary_store.dart';
import 'hospital_bag.dart';
import 'identity/data/identity_repository.dart';

class FamilyPreparation extends StatefulWidget {
  const FamilyPreparation(this.owner, this.repo, this.active, {super.key});
  final String owner;
  final IdentityRepository repo;
  final bool Function() active;
  @override
  State<FamilyPreparation> createState() => _PreparationState();
}

class _PreparationState extends State<FamilyPreparation> {
  final hospital = TextEditingController(),
      family = TextEditingController(),
      names = TextEditingController();
  final revision = IdentityRepository.sessionRevision.value,
      scope = IdentityRepository.receiptScope.value;
  BagPlan? saved;
  String season = '未定', message = '';
  bool busy = false;
  bool get active =>
      mounted &&
      widget.active() &&
      revision == IdentityRepository.sessionRevision.value &&
      scope == IdentityRepository.receiptScope.value;
  Future<bool> verify() async =>
      active &&
      await widget.repo.personalStage(widget.owner, revision) ==
          PersonalStage.pregnant &&
      active;
  @override
  void dispose() {
    hospital.dispose();
    family.dispose();
    names.dispose();
    super.dispose();
  }

  Future<void> run({bool save = false}) async {
    if (!active || busy) return;
    setState(() {
      busy = true;
      message = '';
    });
    try {
      final result = await bagPlan(
        widget.owner,
        verify,
        expected: saved,
        save: save
            ? (
                season: season,
                hospital: hospital.text,
                family: family.text,
                names: names.text,
              )
            : null,
      );
      if (!active) return;
      saved = result;
      season = result.season;
      hospital.text = result.hospital;
      family.text = result.family;
      names.text = result.names;
      if (save) message = '准备记录已保存在本人设备';
    } catch (_) {
      message = '未能核对，请检查字数并重新打开个人工具';
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  Widget field(String label, TextEditingController c, int limit) => TextField(
    key: ValueKey(label),
    controller: c,
    maxLength: limit,
    maxLines: 3,
    enableSuggestions: false,
    autocorrect: false,
    enableIMEPersonalizedLearning: false,
    enabled: !busy,
    onChanged: (_) => setState(() => message = ''),
    decoration: InputDecoration(labelText: label),
  );
  @override
  Widget build(BuildContext context) => ExpansionTile(
    title: const Text('家庭准备清单'),
    onExpansionChanged: (open) {
      if (open && saved == null) run();
    },
    children: [
      const Text('仅本人本机。请按医院给你的清单填写，逐项对照下方待产包。保存记录不会创建任务或孩子档案。'),
      if (saved != null) ...[
        Wrap(
          spacing: 8,
          children: [
            for (final s in bagSeasons)
              ChoiceChip(
                label: Text(s),
                selected: season == s,
                onSelected: busy
                    ? null
                    : (_) => setState(() {
                        season = s;
                        message = '';
                      }),
              ),
          ],
        ),
        Text(switch (season) {
          '夏' => '核对换洗衣物和晾晒条件',
          '冬' => '核对出行保暖用品',
          '春' || '秋' => '核对早晚温差和可增减的衣物',
          _ => '选择预计季节，按当地天气调整',
        }),
        field('医院清单（本人录入）', hospital, 600),
        field('家庭需要与分工草稿', family, 600),
        field('备用名字', names, 120),
        FilledButton(
          onPressed: busy ? null : () => run(save: true),
          child: const Text('保存准备记录'),
        ),
        const Text(
          '在待产包增减物品或调整数量。缺件先加入本人待办，再到待办逐件预览并确认邀请。自写的信请在下方「给未来的宝宝写信」单独保存。',
        ),
        HospitalBag(widget.owner, widget.repo, verify, () async {}),
      ],
      if (message.isNotEmpty) Text(message),
      if (!busy && saved == null)
        TextButton(onPressed: run, child: const Text('重新读取准备记录')),
    ],
  );
}

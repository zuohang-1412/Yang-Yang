import 'package:material_ui/material_ui.dart';

import 'diary_store.dart';
import 'identity/data/identity_repository.dart';

class MealFavorites extends StatefulWidget {
  const MealFavorites(
    this.owner,
    this.repo,
    this.stage,
    this.active, {
    super.key,
  });
  final PersonalStage stage;
  final String owner;
  final IdentityRepository repo;
  final bool Function() active;
  @override
  State<MealFavorites> createState() => _FavoritesState();
}

enum _Mode { list, edit, preview, remove }

class _FavoritesState extends State<MealFavorites> {
  final revision = IdentityRepository.sessionRevision.value,
      scope = IdentityRepository.receiptScope.value;
  bool get active =>
      mounted &&
      widget.active() &&
      revision == IdentityRepository.sessionRevision.value &&
      scope == IdentityRepository.receiptScope.value;
  Future<bool> verify() async =>
      active &&
      await widget.repo.personalStage(widget.owner, revision) == widget.stage &&
      active;
  Favorites? items;
  String? id;
  String kind = favoriteKinds.first, message = '';
  final fields = List.generate(4, (_) => TextEditingController());
  final amounts = {
    for (final name in foodUnits.keys) name: TextEditingController(),
  };
  final selected = <String>{};
  bool busy = false;
  _Mode mode = _Mode.list;
  @override
  void dispose() {
    for (final c in [...fields, ...amounts.values]) {
      c.dispose();
    }
    super.dispose();
  }

  void showMode(_Mode next, [String? key]) {
    final item = items?[key];
    setState(() {
      id = key;
      mode = next;
      message = '';
      selected.clear();
      kind = item?.kind ?? favoriteKinds.first;
      final values = [item?.title, item?.source, item?.caution, item?.note];
      for (var i = 0; i < 4; i++) {
        fields[i].text = values[i] ?? '';
      }
      for (final e in amounts.entries) {
        e.value.text = item?.foods[e.key]?.toString() ?? '';
      }
    });
  }

  Future<void> run() async {
    if (!active || busy) return;
    setState(() {
      busy = true;
      message = '';
    });
    try {
      MealFavorite? save;
      if (mode == _Mode.edit) {
        final values = fields.map((c) => c.text.trim()).toList();
        if (values[0].isEmpty || values[1].isEmpty) {
          message = '请填写标题和来源';
          return;
        }
        final foods = <String, int>{};
        if (favoriteKinds.indexOf(kind) < 2) {
          for (final e in amounts.entries) {
            if (e.value.text.isEmpty) continue;
            if (!RegExp(r'^[1-9][0-9]{0,3}$').hasMatch(e.value.text)) {
              message = '请填写 1 到 9999 的整数，或留空';
              return;
            }
            foods[e.key] = int.parse(e.value.text);
          }
        }
        save = (
          kind: kind,
          title: values[0],
          source: values[1],
          caution: values[2],
          note: values[3],
          foods: Map.unmodifiable(foods),
        );
      }
      final purchase = mode == _Mode.preview;
      final result = await mealFavorites(
        widget.owner,
        verify,
        id: id,
        expected: items?[id],
        save: save,
        buy: purchase ? Set.of(selected) : null,
      );
      if (!active) return;
      items = result;
      showMode(_Mode.list);
      if (purchase) message = '已加入本人待办。邀请家人需另行预览确认。';
    } catch (_) {
      message = '未完成，请核对重复采购、收藏变化或登录状态后重试';
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  Widget button(String label, VoidCallback action) =>
      TextButton(onPressed: busy ? null : action, child: Text(label));
  Widget field(String label, TextEditingController c, {bool number = false}) =>
      TextField(
        controller: c,
        key: ValueKey(label),
        enabled: !busy,
        maxLength: number ? 4 : 300,
        keyboardType: number ? TextInputType.number : TextInputType.text,
        enableSuggestions: false,
        autocorrect: false,
        enableIMEPersonalizedLearning: false,
        decoration: InputDecoration(labelText: label),
      );
  @override
  Widget build(BuildContext context) {
    final item = items?[id];
    return ExpansionTile(
      title: const Text('孕产饮食与课程'),
      onExpansionChanged: (open) {
        if (open && items == null) run();
        if (!open && !busy) showMode(_Mode.list);
      },
      children: [
        const Text('仅本人本机。来源由你填写，音乐只记出处。禁忌仅供自己核对，不提供诊疗建议。'),
        if (message.isNotEmpty) Text(message),
        if (items == null && !busy) button('重新读取收藏', run),
        if (items != null && mode == _Mode.list) ...[
          button('新增收藏', () => showMode(_Mode.edit)),
          for (final e in items!.entries)
            ExpansionTile(
              key: ValueKey(e.key),
              title: Text(e.value.title),
              subtitle: Text(e.value.kind),
              children: [
                Text('来源 · ${e.value.source}'),
                if (e.value.caution.isNotEmpty)
                  Text('个人禁忌 · ${e.value.caution}'),
                if (e.value.note.isNotEmpty) Text('私密备注 · ${e.value.note}'),
                for (final f in e.value.foods.entries)
                  Text('${f.key} ${f.value} ${foodUnits[f.key]}'),
                Wrap(
                  children: [
                    button('修改收藏', () => showMode(_Mode.edit, e.key)),
                    button('删除收藏', () => showMode(_Mode.remove, e.key)),
                    if (e.value.foods.isNotEmpty)
                      button('生成买菜单', () => showMode(_Mode.preview, e.key)),
                  ],
                ),
              ],
            ),
        ],
        if (mode == _Mode.edit) ...[
          Wrap(
            children: [
              for (final k in favoriteKinds)
                ChoiceChip(
                  label: Text(k),
                  selected: k == kind,
                  onSelected: busy
                      ? null
                      : (_) => setState(() {
                          kind = k;
                        }),
                ),
            ],
          ),
          field('收藏标题', fields[0]),
          field('资料来源', fields[1]),
          field('个人禁忌', fields[2]),
          field('私密备注', fields[3]),
          if (favoriteKinds.indexOf(kind) < 2)
            ExpansionTile(
              title: const Text('选择食材与用量'),
              children: [
                for (final e in amounts.entries)
                  field('${e.key}（${foodUnits[e.key]}）', e.value, number: true),
              ],
            )
          else
            const Text('课程和音乐不保存食材'),
          button('保存收藏', run),
        ],
        if (mode == _Mode.remove) ...[
          Text('删除「${item!.title}」？已有采购将保留。'),
          button('确认删除收藏', run),
        ],
        if (mode == _Mode.preview) ...[
          const Text('只将勾选的以下内容加入本人待办。请先核对个人禁忌。本机已有同名未完成待办时整单不添加，请另查家庭指派。'),
          for (final e in item!.foods.entries)
            CheckboxListTile(
              title: Text(foodPurchase(e.key, e.value).title),
              value: selected.contains(e.key),
              onChanged: busy
                  ? null
                  : (v) => setState(() {
                      if (v == true) {
                        selected.add(e.key);
                      } else {
                        selected.remove(e.key);
                      }
                    }),
            ),
          if (selected.isNotEmpty) button('确认加入本人采购', run),
        ],
        if (mode != _Mode.list) button('取消操作', () => showMode(_Mode.list)),
      ],
    );
  }
}

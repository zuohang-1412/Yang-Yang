import 'package:material_ui/material_ui.dart';

Future<bool?> confirmRemoval(
  BuildContext context,
  String impact, {
  bool localOnly = false,
  ValueChanged<int>? onDays,
}) => showDialog<bool>(
  context: context,
  builder: (c) => AlertDialog(
    title: Text(localOnly ? '从我这里移除？' : '删除这条记录？'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(impact),
        if (onDays != null)
          DropdownButtonFormField<int>(
            initialValue: 30,
            decoration: const InputDecoration(labelText: '回收站期限'),
            items: [
              for (final d in [30, 7])
                DropdownMenuItem(value: d, child: Text('$d 天')),
            ],
            onChanged: (v) => onDays(v!),
          ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(c, false),
        child: const Text('取消'),
      ),
      TextButton(
        onPressed: () => Navigator.pop(c, true),
        child: Text(localOnly ? '确认移除' : '确认删除'),
      ),
    ],
  ),
);

String trashTiming(String start, String end) {
  String local(String value) =>
      DateTime.parse(value).toLocal().toString().substring(0, 16);
  return '移入 ${local(start)} · 到期 ${local(end)}';
}
